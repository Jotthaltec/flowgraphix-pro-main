-- Ciclo da proposta (fase 2 do plano de integração): validade, link público,
-- expiração e conversão depois do aceite.
--
-- 1. Data civil de São Paulo em todo o ciclo (store.today_sp). Antes, o link
--    público, a resposta do cliente e a conversão comparavam a validade com
--    current_date (UTC): a proposta "vencia" às 21h do último dia, enquanto a
--    trava de envio (20261127020000) já usava São Paulo.
-- 2. Link público não some: proposta vencida, respondida ou convertida abre em
--    modo leitura (o cliente vê o aviso em vez de "página não encontrada").
--    Só rascunho continua invisível. O RPC devolve `can_respond`.
-- 3. Expiração registrada: proposta aguardando resposta e vencida vira
--    "expirado", com histórico, ao ser aberta pelo link e por um agendamento
--    diário (store.expire_overdue_quotes, 03:05 de Brasília).
-- 4. Aceite congela a proposta: orçamento aprovado dentro da validade pode
--    virar pedido depois do vencimento. Valor e itens continuam conferidos.
--    Os valores do pedido vêm dos itens gravados no orçamento, nunca do
--    catálogo atual (teste 32).

create or replace function store.today_sp()
returns date
language sql
stable
set search_path = ''
as $$ select (pg_catalog.now() at time zone 'America/Sao_Paulo')::date $$;

grant execute on function store.today_sp() to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Expiração

create or replace function store.expire_overdue_quotes()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  with vencidas as (
    update store.quotes q
       set status = 'expirado'
     where q.status in ('enviado', 'visualizado', 'em_negociacao')
       and q.valid_until is not null
       and q.valid_until < store.today_sp()
       and q.is_demo is not true
    returning q.id, q.valid_until
  )
  insert into store.quote_history (quote_id, action, note, actor_label)
  select v.id, 'expirado',
         'Validade vencida em ' || pg_catalog.to_char(v.valid_until, 'DD/MM/YYYY') || '.',
         'Sistema'
    from vencidas v;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function store.expire_overdue_quotes() from public, anon, authenticated;

create extension if not exists pg_cron;
select cron.schedule(
  'store-expire-overdue-quotes',
  '5 6 * * *', -- 06:05 UTC = 03:05 em Brasília
  $job$select store.expire_overdue_quotes()$job$
);

-- ---------------------------------------------------------------------------
-- Link público

create or replace function store.get_public_quote(token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_result jsonb;
  v_quote store.quotes%rowtype;
  v_today date := store.today_sp();
  v_open boolean;
begin
  select * into v_quote
    from store.quotes q
   where q.public_token = $1
     and q.status <> 'rascunho'
   for update;
  if v_quote.id is null then return null; end if;

  v_open := v_quote.status in ('enviado', 'visualizado', 'em_negociacao');

  if v_open and v_quote.valid_until is not null and v_quote.valid_until < v_today
     and v_quote.is_demo is not true then
    -- Venceu sem resposta: registra a expiração uma vez.
    update store.quotes q set status = 'expirado' where q.id = v_quote.id;
    insert into store.quote_history (quote_id, action, note, actor_label)
    values (v_quote.id, 'expirado',
            'Validade vencida em ' || pg_catalog.to_char(v_quote.valid_until, 'DD/MM/YYYY') || '.',
            'Sistema');
    v_open := false;
  elsif v_open then
    update store.quotes q
       set status = case when q.status = 'enviado' then 'visualizado' else q.status end,
           viewed_at = coalesce(q.viewed_at, pg_catalog.now())
     where q.id = v_quote.id;

    insert into store.quote_history (quote_id, action, note, actor_label)
    select v_quote.id, 'visualizado', 'Proposta aberta pelo link público.', 'Cliente'
    where not exists (
      select 1 from store.quote_history h where h.quote_id = v_quote.id and h.action = 'visualizado'
    );
  end if;

  select jsonb_build_object(
    'id', q.id, 'number', q.number, 'status', q.status, 'title', q.title,
    'can_respond', v_open and (q.valid_until is null or q.valid_until >= v_today),
    'subtotal', q.subtotal, 'discount_total', q.discount_total,
    'shipping_cost', q.shipping_cost, 'total', q.total,
    'payment_terms', q.payment_terms, 'shipping_method', q.shipping_method,
    'delivery_days', q.delivery_days, 'notes', q.notes,
    'valid_until', q.valid_until, 'created_at', q.created_at,
    'responded_at', q.responded_at,
    'contact_name', q.contact_name,
    'issuer', jsonb_build_object(
      'name', coalesce(r.company_name, c.name, 'Nexus Printi'),
      'logo_url', coalesce(r.logo_url, c.logo_url),
      'email', c.email, 'phone', coalesce(c.whatsapp, c.phone)
    ),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'description', i.description, 'detail', i.detail, 'quantity', i.quantity,
        'unit_price', i.unit_price, 'total_price', i.total_price
      ) order by i.position)
      from store.quote_items i where i.quote_id = q.id
    ), '[]'::jsonb)
  ) into v_result
  from store.quotes q
  left join store.reseller_profiles r on r.profile_id = q.reseller_id
  left join public.profiles p on p.user_id = coalesce(q.created_by, q.seller_id)
  left join public.companies c on c.id = p.company_id
  where q.id = v_quote.id;
  return v_result;
end;
$function$;

create or replace function store.respond_public_quote(token text, decision text, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_quote store.quotes%rowtype;
begin
  if decision not in ('aprovado','recusado','em_negociacao') then
    return jsonb_build_object('ok', false, 'error', 'Resposta inválida.');
  end if;
  if length(coalesce(message,'')) > 2000 then
    return jsonb_build_object('ok', false, 'error', 'Mensagem muito longa.');
  end if;

  select * into v_quote from store.quotes q
    where q.public_token = $1 for update;
  if v_quote.id is null
     or v_quote.status not in ('enviado','visualizado','em_negociacao')
     or (v_quote.valid_until is not null and v_quote.valid_until < store.today_sp()) then
    return jsonb_build_object('ok', false, 'error', 'Proposta inválida, expirada ou já respondida.');
  end if;

  update store.quotes q
     set status = decision, responded_at = pg_catalog.now()
   where q.id = v_quote.id;
  insert into store.quote_history (quote_id, action, note, actor_label)
  values (v_quote.id, decision, nullif(pg_catalog.btrim(message),''), coalesce(v_quote.contact_name,'Cliente'));

  if v_quote.created_by is not null then
    insert into store.notifications (profile_id, event, title, body, link)
    values (
      v_quote.created_by,
      case when decision = 'aprovado' then 'orcamento_aprovado' else 'orcamento_enviado' end,
      'Orçamento ' || v_quote.number || ': ' || decision,
      coalesce(nullif(pg_catalog.btrim(message),''), 'O cliente respondeu à proposta.'),
      '/admin/orcamentos/' || v_quote.id
    );
  end if;
  return jsonb_build_object('ok', true, 'status', decision);
end;
$function$;

-- ---------------------------------------------------------------------------
-- Aceite congela a proposta

create or replace function store.guard_quote_approval()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_verb text;
begin
  if new.status not in ('enviado', 'aprovado', 'convertido')
     or new.status is not distinct from old.status
     or new.is_demo is true then
    return new;
  end if;

  v_verb := case new.status when 'enviado' then 'envia-lo' else 'aprova-lo' end;

  -- Mesma ordem da versão anterior: valor, depois itens.
  if coalesce(new.total, 0) <= 0 then
    raise exception 'Defina o valor do orcamento antes de %.', v_verb using errcode = '22023';
  end if;
  if not exists (select 1 from store.quote_items i where i.quote_id = new.id) then
    raise exception 'Inclua ao menos um item no orcamento antes de %.', v_verb using errcode = '22023';
  end if;
  if exists (
    select 1 from store.quote_items i
    where i.quote_id = new.id
      and (coalesce(i.quantity, 0) <= 0 or coalesce(i.unit_price, 0) < 0 or coalesce(i.total_price, 0) < 0)
  ) then
    raise exception 'Ha item com quantidade ou valor invalido. Corrija antes de %.', v_verb using errcode = '22023';
  end if;
  -- Validade: vale para envio e aprovação. A conversão de um orçamento já
  -- aprovado não depende dela (o aceite foi dentro do prazo).
  if new.valid_until is not null and new.valid_until < store.today_sp()
     and not (new.status = 'convertido' and old.status = 'aprovado') then
    raise exception 'Proposta vencida em %. Atualize a validade antes de %.',
      pg_catalog.to_char(new.valid_until, 'DD/MM/YYYY'), v_verb using errcode = '22023';
  end if;
  return new;
end;
$$;

create or replace function store.convert_quote_to_order(p_quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := (select auth.uid());
  v_quote store.quotes%rowtype;
  v_items jsonb;
  v_order jsonb;
begin
  if v_actor is null then
    raise exception 'Sessão expirada.' using errcode = '42501';
  end if;
  select * into v_quote from store.quotes q where q.id = p_quote_id for update;
  if v_quote.id is null then
    raise exception 'Orçamento não encontrado.' using errcode = 'P0002';
  end if;
  if v_quote.converted_order_id is not null then
    select jsonb_build_object('id', o.id, 'number', o.number, 'reused', true)
      into v_order from store.orders o where o.id = v_quote.converted_order_id;
    return v_order;
  end if;
  -- Aprovado é a única entrada; a validade foi conferida no aceite.
  if v_quote.status <> 'aprovado' then
    raise exception 'Somente orçamento aprovado pode virar pedido.' using errcode = '22023';
  end if;
  if not (
    store.is_staff()
    or v_quote.created_by = v_actor
    or v_quote.reseller_id = v_actor
    or v_quote.seller_id = v_actor
  ) then
    raise exception 'Sem permissão para converter este orçamento.' using errcode = '42501';
  end if;

  select jsonb_agg(jsonb_build_object(
    'product_id', i.product_id,
    'product_name', i.description,
    'quantity', i.quantity,
    'unit_price', i.unit_price,
    'base_price', i.base_price,
    'options', i.options,
    'production_days', coalesce(i.production_days, 3),
    'notes', i.detail
  ) order by i.position) into v_items
  from store.quote_items i where i.quote_id = v_quote.id;
  if v_items is null then
    raise exception 'Orçamento sem itens.' using errcode = '22023';
  end if;

  perform set_config('app.trusted_order', 'true', true);

  v_order := store.create_order(
    jsonb_build_object(
      'customer_id', v_quote.customer_id,
      'profile_id', coalesce(v_quote.profile_id, v_actor),
      'reseller_id', v_quote.reseller_id,
      'seller_id', v_quote.seller_id,
      'quote_id', v_quote.id,
      'status', 'aguardando_pagamento',
      'payment_status', 'pendente',
      'payment_method', 'combinado',
      'subtotal', v_quote.subtotal,
      'discount_total', v_quote.discount_total,
      'coupon_discount', 0,
      'shipping_cost', v_quote.shipping_cost,
      'total', v_quote.total,
      'credit_used', 0,
      'shipping_method', coalesce(v_quote.shipping_method, 'frete_combinado'),
      'estimated_delivery', store.today_sp() + coalesce(v_quote.delivery_days, 5),
      'notes', v_quote.notes,
      'source', 'orcamento',
      'create_production', false
    ),
    v_items,
    'quote:' || v_quote.id::text
  );

  update store.quotes
     set status = 'convertido', converted_order_id = (v_order->>'id')::uuid
   where id = v_quote.id;
  insert into store.quote_history (quote_id, action, note, actor_id, actor_label)
  values (
    v_quote.id, 'convertido', 'Pedido ' || (v_order->>'number') || ' gerado.',
    v_actor, (select p.full_name from store.profiles p where p.id = v_actor)
  );
  return v_order;
end;
$function$;
