-- Desfaz 20261129020000_regras_comerciais. Volta respond_public_quote e
-- guard_quote_approval à versão de 20261129010000, recoloca a exigência de caixa
-- aberto na venda de balcão recebida e remove a trava de saída do pedido e a
-- alçada de desconto. Pedidos já gerados por aceite continuam existindo.

drop trigger if exists tr_guard_order_release on store.orders;
drop function if exists store.guard_order_release();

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

do $$
declare
  -- Sem CR: a função original veio de arquivo com quebra de linha do Windows.
  v_def text := replace(pg_get_functiondef('store.create_order'::regproc), E'', '');
  v_new text := $new$    -- Caixa aberto é opcional (decisão de 28/11/2026): sem caixa, o
    -- pagamento fica registrado no pedido e no financeiro, sem movimento de caixa.
    if v_cash_session_id is not null and v_total > 0 then$new$;
  v_old text := $old$    if v_cash_session_id is null then
      raise exception 'Abra o caixa antes de registrar uma venda de balcao recebida.' using errcode = 'P0001';
    end if;
    if v_total > 0 then$old$;
begin
  v_old := replace(v_old, E'', '');
  v_new := replace(v_new, E'', '');
  if position(v_new in v_def) = 0 then
    raise exception 'create_order mudou: trecho do caixa não encontrado.';
  end if;
  execute replace(v_def, v_new, v_old);
end $$;

drop function if exists store.approve_quote_discount(uuid, text);
drop function if exists store.request_quote_discount_approval(uuid, text);
drop function if exists store.quote_discount_limit(store.quotes);
drop function if exists store.quote_discount_pct(store.quotes);

alter table store.quotes
  drop column if exists discount_approved_at,
  drop column if exists discount_approved_by,
  drop column if exists discount_approved_pct;
