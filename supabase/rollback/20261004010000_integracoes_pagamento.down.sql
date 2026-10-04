-- Desfaz 20261004010000_integracoes_pagamento.sql.
-- Remove as funções de integração e devolve store.confirm_order_payment à versão
-- de 20261003020000. As tabelas integration_events e integration_health ficam
-- (histórico de eventos e saúde não se apaga num rollback de código); para
-- removê-las de vez: drop table store.integration_events, store.integration_health.
begin;

drop function if exists store.apply_gateway_payment(text, uuid, text, text, numeric, text);
drop function if exists store.register_gateway_charge(uuid, text, text, text);
drop function if exists store.finish_integration_event(uuid, text, uuid, text);
drop function if exists store.record_integration_event(text, text, text, text, jsonb);
drop function if exists store.record_integration_health(text, boolean, text);

create or replace function store.confirm_order_payment(p_order_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order store.orders%rowtype;
  v_status text;
  v_note text := nullif(pg_catalog.btrim(coalesce(p_note, '')), '');
begin
  if not store.is_staff() then
    raise exception 'Sem permissão para confirmar pagamentos.' using errcode = '42501';
  end if;
  if v_note is not null and pg_catalog.length(v_note) > 500 then
    raise exception 'Observação muito longa.' using errcode = '22023';
  end if;

  select * into v_order from store.orders where id = p_order_id for update;
  if not found then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
  if v_order.status = 'cancelado' then
    raise exception 'Pedido cancelado não recebe pagamento.' using errcode = '22023';
  end if;
  if v_order.payment_status = 'pago' then
    return jsonb_build_object('already', true, 'status', v_order.status, 'payment_status', 'pago');
  end if;

  v_status := case
    when v_order.status in ('pedido_recebido', 'aguardando_pagamento', 'pagamento_analise') then 'pago'
    else v_order.status
  end;

  -- O gatilho de histórico usa esta observação; os gatilhos de pagamento lançam
  -- o financeiro (store.post_finance_entry) e as comissões na mesma transação.
  perform pg_catalog.set_config('app.status_note', coalesce(v_note, 'Pagamento confirmado.'), true);
  update store.orders set payment_status = 'pago', status = v_status where id = p_order_id;
  perform pg_catalog.set_config('app.status_note', '', true);

  update store.payments
     set status = 'pago', paid_at = pg_catalog.now(), note = coalesce(v_note, note, 'Pagamento confirmado.')
   where order_id = p_order_id and status in ('pendente', 'processando');

  perform store.log_operation(
    'pagamento_confirmado', 'orders', p_order_id,
    coalesce(v_note, 'Pagamento confirmado.'),
    jsonb_build_object('from_status', v_order.status, 'to_status', v_status,
                       'from_payment_status', v_order.payment_status)
  );

  return jsonb_build_object('already', false, 'status', v_status, 'payment_status', 'pago');
end;
$$;

revoke all on function store.confirm_order_payment(uuid, text) from public, anon;
grant execute on function store.confirm_order_payment(uuid, text) to authenticated;

drop function if exists store._apply_order_payment(uuid, text);

commit;
