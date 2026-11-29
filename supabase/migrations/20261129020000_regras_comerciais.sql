-- Regras comerciais da fase 2 (decididas pelo dono em 28/11/2026).
--
-- 1. Aceite pelo link gera o pedido na hora. respond_public_quote converte o
--    orçamento aprovado em pedido na mesma transação, em nome de quem emitiu a
--    proposta (created_by, ou o vendedor). Se a conversão falhar, o aceite
--    fica registrado e a equipe é avisada para converter manualmente.
-- 2. Alçada de desconto: cada vendedor tem um limite
--    (store.seller_profiles.discount_limit_pct, definido pelo admin). Proposta
--    com desconto acima do limite de quem a criou só é enviada depois que um
--    admin aprova aquele desconto (store.approve_quote_discount). Admin não
--    tem limite; revendedor define o próprio preço e não passa por alçada.
--    Quem não tem limite cadastrado tem limite 0.
-- 3. Venda no balcão não exige caixa aberto: com caixa aberto do operador a
--    venda recebida entra no caixa; sem caixa, o pagamento é registrado
--    normalmente (financeiro pelo gatilho de sempre).
-- 4. Pedido a receber não sai sem pagamento: só pedido pago (ou faturado,
--    que é a venda a prazo aprovada para revenda) passa para enviado,
--    entregue ou concluído.

-- ---------------------------------------------------------------------------
-- 2. Alçada de desconto

alter table store.quotes
  add column if not exists discount_approved_pct numeric(5,2),
  add column if not exists discount_approved_by uuid references store.profiles(id),
  add column if not exists discount_approved_at timestamptz;

comment on column store.quotes.discount_approved_pct is
  'Desconto (%) aprovado por admin acima da alçada de quem criou a proposta.';

-- Desconto da proposta em % do subtotal (0 sem subtotal).
create or replace function store.quote_discount_pct(p_quote store.quotes)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case when coalesce(p_quote.subtotal, 0) > 0
              then pg_catalog.round(coalesce(p_quote.discount_total, 0) / p_quote.subtotal * 100, 2)
              else 0 end
$$;

-- Limite de desconto (%) de quem criou a proposta; null = sem limite.
create or replace function store.quote_discount_limit(p_quote store.quotes)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p.role in ('admin', 'revendedor') then null
    when p.id is null then null  -- pedido do site, sem emissor: nada a conferir
    else coalesce(sp.discount_limit_pct, 0)
  end
  from (select p_quote.created_by as id) c
  left join store.profiles p on p.id = c.id
  left join store.seller_profiles sp on sp.profile_id = c.id
$$;

create or replace function store.approve_quote_discount(p_quote_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := (select auth.uid());
  v_quote store.quotes%rowtype;
  v_pct numeric;
begin
  if not exists (select 1 from store.profiles p where p.id = v_actor and p.role = 'admin' and p.active) then
    raise exception 'Somente administrador aprova desconto acima da alçada.' using errcode = '42501';
  end if;
  select * into v_quote from store.quotes q where q.id = p_quote_id for update;
  if v_quote.id is null then
    raise exception 'Orçamento não encontrado.' using errcode = 'P0002';
  end if;
  v_pct := store.quote_discount_pct(v_quote);
  update store.quotes
     set discount_approved_pct = v_pct, discount_approved_by = v_actor, discount_approved_at = pg_catalog.now()
   where id = p_quote_id;
  insert into store.quote_history (quote_id, action, note, actor_id, actor_label)
  values (p_quote_id, 'desconto_aprovado',
          'Desconto de ' || pg_catalog.replace(v_pct::text, '.', ',') || '% aprovado.'
            || coalesce(' ' || nullif(pg_catalog.btrim(p_note), ''), ''),
          v_actor, (select p.full_name from store.profiles p where p.id = v_actor));
  if v_quote.created_by is not null and v_quote.created_by <> v_actor then
    insert into store.notifications (profile_id, event, title, body, link)
    values (v_quote.created_by, 'orcamento_desconto_aprovado',
            'Desconto aprovado: ' || v_quote.number,
            'Desconto de ' || pg_catalog.replace(v_pct::text, '.', ',') || '% liberado. A proposta já pode ser enviada.',
            '/vendas/orcamentos/' || v_quote.id);
  end if;
  return jsonb_build_object('ok', true, 'approved_pct', v_pct);
end;
$$;

create or replace function store.request_quote_discount_approval(p_quote_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := (select auth.uid());
  v_quote store.quotes%rowtype;
  v_pct numeric;
  v_limit numeric;
begin
  select * into v_quote from store.quotes q where q.id = p_quote_id for update;
  if v_quote.id is null then
    raise exception 'Orçamento não encontrado.' using errcode = 'P0002';
  end if;
  if not (store.is_staff() or v_quote.created_by = v_actor or v_quote.seller_id = v_actor) then
    raise exception 'Sem permissão para este orçamento.' using errcode = '42501';
  end if;
  v_pct := store.quote_discount_pct(v_quote);
  v_limit := store.quote_discount_limit(v_quote);
  if v_limit is null or v_pct <= v_limit or v_pct <= coalesce(v_quote.discount_approved_pct, -1) then
    return jsonb_build_object('ok', true, 'needed', false);
  end if;
  insert into store.quote_history (quote_id, action, note, actor_id, actor_label)
  values (p_quote_id, 'desconto_solicitado',
          'Pedido de aprovação: desconto de ' || pg_catalog.replace(v_pct::text, '.', ',') || '% (limite '
            || pg_catalog.replace(v_limit::text, '.', ',') || '%).'
            || coalesce(' ' || nullif(pg_catalog.btrim(p_note), ''), ''),
          v_actor, (select p.full_name from store.profiles p where p.id = v_actor));
  insert into store.notifications (profile_id, event, title, body, link)
  select p.id, 'orcamento_desconto_solicitado',
         'Aprovar desconto: ' || v_quote.number,
         'Desconto de ' || pg_catalog.replace(v_pct::text, '.', ',') || '% acima do limite de '
           || pg_catalog.replace(v_limit::text, '.', ',') || '%.',
         '/admin/orcamentos/' || v_quote.id
    from store.profiles p where p.role = 'admin' and p.active;
  return jsonb_build_object('ok', true, 'needed', true, 'pct', v_pct, 'limit', v_limit);
end;
$$;

revoke all on function store.approve_quote_discount(uuid, text) from public, anon;
revoke all on function store.request_quote_discount_approval(uuid, text) from public, anon;
grant execute on function store.approve_quote_discount(uuid, text) to authenticated;
grant execute on function store.request_quote_discount_approval(uuid, text) to authenticated;
grant execute on function store.quote_discount_pct(store.quotes) to authenticated;
grant execute on function store.quote_discount_limit(store.quotes) to authenticated;

-- Trava: mesma de 20261129010000 + alçada de desconto no envio.
create or replace function store.guard_quote_approval()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_verb text;
  v_pct numeric;
  v_limit numeric;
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
  -- Alçada: desconto acima do limite de quem criou precisa de aprovação do admin.
  if new.status = 'enviado' then
    v_pct := store.quote_discount_pct(new);
    v_limit := store.quote_discount_limit(new);
    if v_limit is not null and v_pct > v_limit and v_pct > coalesce(new.discount_approved_pct, -1) then
      raise exception '%', 'Desconto de ' || pg_catalog.replace(v_pct::text, '.', ',')
        || '% acima do seu limite de ' || pg_catalog.replace(v_limit::text, '.', ',')
        || '%. Peca aprovacao a um administrador antes de envia-lo.'
        using errcode = '22023';
    end if;
  end if;
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- 1. Aceite pelo link gera o pedido na hora

create or replace function store.respond_public_quote(token text, decision text, message text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_quote store.quotes%rowtype;
  v_issuer uuid;
  v_claims text;
  v_order jsonb;
  v_error text;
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

  -- Aceite: gera o pedido em nome de quem emitiu a proposta.
  if decision = 'aprovado' then
    select p.id into v_issuer
      from store.profiles p
     where p.id = coalesce(v_quote.created_by, v_quote.seller_id) and p.active;
    if v_issuer is not null then
      v_claims := current_setting('request.jwt.claims', true);
      begin
        perform pg_catalog.set_config('request.jwt.claims',
          json_build_object('sub', v_issuer, 'role', 'authenticated')::text, true);
        perform pg_catalog.set_config('request.jwt.claim.sub', v_issuer::text, true);
        v_order := store.convert_quote_to_order(v_quote.id);
      exception when others then
        v_error := sqlerrm;
      end;
      perform pg_catalog.set_config('request.jwt.claims', coalesce(v_claims, ''), true);
      perform pg_catalog.set_config('request.jwt.claim.sub', '', true);
    else
      v_error := 'proposta sem emissor ativo';
    end if;

    if v_error is not null then
      insert into store.quote_history (quote_id, action, note, actor_label)
      values (v_quote.id, 'conversao_pendente',
              'Pedido não gerado automaticamente (' || v_error || '). Converta pelo painel.', 'Sistema');
    end if;
  end if;

  if v_quote.created_by is not null then
    insert into store.notifications (profile_id, event, title, body, link)
    values (
      v_quote.created_by,
      case when decision = 'aprovado' then 'orcamento_aprovado' else 'orcamento_enviado' end,
      'Orçamento ' || v_quote.number || ': ' || decision
        || case when v_order is not null then ' — pedido ' || (v_order->>'number') || ' gerado'
                when decision = 'aprovado' then ' — converta em pedido'
                else '' end,
      coalesce(nullif(pg_catalog.btrim(message),''), 'O cliente respondeu à proposta.'),
      '/admin/orcamentos/' || v_quote.id
    );
  end if;
  return jsonb_build_object('ok', true, 'status',
    case when v_order is not null then 'convertido' else decision end,
    'order_number', v_order->>'number');
end;
$function$;

-- ---------------------------------------------------------------------------
-- 3. Balcão sem caixa obrigatório (só o trecho do caixa muda em create_order)

do $$
declare
  -- Sem CR: a função original veio de arquivo com quebra de linha do Windows.
  v_def text := replace(pg_get_functiondef('store.create_order'::regproc), E'', '');
  v_old text := $old$    if v_cash_session_id is null then
      raise exception 'Abra o caixa antes de registrar uma venda de balcao recebida.' using errcode = 'P0001';
    end if;
    if v_total > 0 then$old$;
  v_new text := $new$    -- Caixa aberto é opcional (decisão de 28/11/2026): sem caixa, o
    -- pagamento fica registrado no pedido e no financeiro, sem movimento de caixa.
    if v_cash_session_id is not null and v_total > 0 then$new$;
begin
  v_old := replace(v_old, E'', '');
  v_new := replace(v_new, E'', '');
  if position(v_old in v_def) = 0 then
    raise exception 'create_order mudou: trecho do caixa não encontrado.';
  end if;
  execute replace(v_def, v_old, v_new);
end $$;

-- ---------------------------------------------------------------------------
-- 4. Pedido a receber não sai sem pagamento

create or replace function store.guard_order_release()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status in ('enviado', 'entregue', 'concluido')
     and new.status is distinct from old.status
     and new.payment_status <> 'pago'
     and new.payment_method <> 'faturado'
     and new.is_demo is not true then
    raise exception 'Pedido sem pagamento confirmado não pode ser enviado, entregue ou concluído. Registre o pagamento antes.'
      using errcode = '22023';
  end if;
  return new;
end;
$$;

drop trigger if exists tr_guard_order_release on store.orders;
create trigger tr_guard_order_release
  before update of status on store.orders
  for each row execute function store.guard_order_release();
