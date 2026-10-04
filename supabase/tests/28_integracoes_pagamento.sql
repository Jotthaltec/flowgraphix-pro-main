-- Integrações (migração 20261004010000): cobrança, webhook de pagamento, eventos
-- e saúde. Transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.act_as(p_user uuid) returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true);
$f$;
create function pg_temp.as_service() returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true),
         set_config('request.jwt.claim.sub', '', true),
         set_config('request.jwt.claim.role', 'service_role', true);
$f$;

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000004b1', 'qa.int.cliente@homolog.local'),
  ('00000000-0000-4000-8000-0000000004b2', 'qa.int.outro@homolog.local')
on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active) values
  ('00000000-0000-4000-8000-0000000004b1', 'cliente', 'QA cliente', 'qa.int.cliente@homolog.local', true),
  ('00000000-0000-4000-8000-0000000004b2', 'cliente', 'QA outro', 'qa.int.outro@homolog.local', true)
on conflict (id) do update set role = excluded.role, active = true;

/* ============================ Cobrança ============================ */
do $$
declare
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000004b1';
  v_outro constant uuid := '00000000-0000-4000-8000-0000000004b2';
  v_order uuid;
  v_res jsonb;
begin
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'aguardando_pagamento', 'pendente', 'pix', 150, 150, 0) returning id into v_order;
  insert into store.payments (order_id, method, status, amount) values (v_order, 'pix', 'pendente', 150);

  perform pg_temp.act_as(v_outro);
  begin
    perform store.register_gateway_charge(v_order, 'mercadopago', 'pref-1', 'https://www.mercadopago.com.br/checkout/x');
    assert false, 'outro cliente não gera cobrança';
  exception when insufficient_privilege then null;
  end;

  perform pg_temp.act_as(v_cliente);
  begin
    perform store.register_gateway_charge(v_order, 'mercadopago', 'pref-1', 'javascript:alert(1)');
    assert false, 'link inválido';
  exception when invalid_parameter_value then null;
  end;

  v_res := store.register_gateway_charge(v_order, 'mercadopago', 'pref-1', 'https://www.mercadopago.com.br/checkout/x');
  assert (select gateway = 'mercadopago' and payment_link like 'https://%' and raw ->> 'charge_id' = 'pref-1'
          from store.payments where order_id = v_order), 'cobrança pendente recebe o checkout';
  -- repetir reaproveita a mesma cobrança
  perform store.register_gateway_charge(v_order, 'mercadopago', 'pref-2', 'https://www.mercadopago.com.br/checkout/y');
  assert (select count(*) = 1 from store.payments where order_id = v_order), 'sem cobrança duplicada';

  raise notice 'cobrança: ok';
end $$;

/* ========================= Eventos e saúde ========================= */
do $$
declare
  v_a jsonb;
  v_b jsonb;
begin
  perform pg_temp.as_service();
  v_a := store.record_integration_event('mercadopago', 'payment:111:qa', 'payment', '111', '{"data":{"id":"111"}}');
  v_b := store.record_integration_event('mercadopago', 'payment:111:qa', 'payment', '111', '{"data":{"id":"111"}}');
  assert v_a ->> 'duplicate' = 'false' and v_b ->> 'duplicate' = 'true', 'segunda entrega é duplicata';
  assert v_a ->> 'id' = v_b ->> 'id', 'mesmo evento';
  assert (select count(*) = 1 from store.integration_events where provider = 'mercadopago' and event_key = 'payment:111:qa'),
    'um registro só';

  perform store.finish_integration_event((v_a ->> 'id')::uuid, 'falhou', null, 'timeout');
  perform store.record_integration_health('mercadopago', false, 'timeout');
  assert (select consecutive_failures = 2 and last_error = 'timeout' from store.integration_health where provider = 'mercadopago'),
    'falhas seguidas contam';
  perform store.finish_integration_event((v_a ->> 'id')::uuid, 'processado', null, null);
  assert (select consecutive_failures = 0 and last_success_at is not null from store.integration_health where provider = 'mercadopago'),
    'sucesso zera as falhas';
  assert (select attempts = 2 and status = 'processado' and last_error is null from store.integration_events where id = (v_a ->> 'id')::uuid),
    'reprocessamento conta tentativa';

  raise notice 'eventos e saúde: ok';
end $$;

/* ======================= Pagamento pelo webhook ======================= */
do $$
declare
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000004b1';
  v_order uuid;
  v_paid uuid;
  v_canc uuid;
  v_res jsonb;
begin
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'aguardando_pagamento', 'pendente', 'pix', 150, 150, 0) returning id into v_order;
  insert into store.payments (order_id, method, status, amount) values (v_order, 'pix', 'pendente', 150);

  -- Cliente ou equipe não chamam a baixa do provedor
  perform pg_temp.act_as(v_cliente);
  set local role authenticated;
  begin
    perform store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'approved', 150, 'BRL');
    assert false, 'só o servidor (service_role) aplica pagamento do provedor';
  exception when insufficient_privilege then null;
  end;
  reset role;

  perform pg_temp.as_service();

  -- Pendente: nada muda no pedido
  v_res := store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'in_process', 150, 'BRL');
  assert (select payment_status = 'pendente' from store.orders where id = v_order), 'pendente não confirma';
  assert (select status = 'processando' and gateway_payment_id = 'pay-1' from store.payments where order_id = v_order),
    'cobrança em processamento';

  -- Valor divergente: falha e nada muda
  begin
    perform store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'approved', 149.50, 'BRL');
    assert false, 'valor divergente';
  exception when invalid_parameter_value then null;
  end;
  assert (select payment_status = 'pendente' from store.orders where id = v_order), 'divergência não confirma';

  -- Aprovado: pedido, cobrança e financeiro numa transação
  v_res := store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'approved', 150, 'BRL');
  assert v_res ->> 'already' = 'false', 'aprovação aplicada';
  assert (select payment_status = 'pago' and status = 'pago' from store.orders where id = v_order), 'pedido pago';
  assert (select count(*) = 1 from store.payments where order_id = v_order and status = 'pago'), 'cobrança paga';
  assert (select count(*) = 1 from store.finance_entries where order_id = v_order and status = 'pago'), 'financeiro';

  -- Webhook repetido: nada duplica
  v_res := store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'approved', 150, 'BRL');
  assert v_res ->> 'already' = 'true', 'repetido é idempotente';
  assert (select count(*) = 1 from store.payments where order_id = v_order), 'sem cobrança nova';
  assert (select count(*) = 1 from store.finance_entries where order_id = v_order), 'sem financeiro duplicado';

  -- Estorno de pedido pago: registra e pede revisão, pedido continua pago
  v_res := store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'refunded', 150, 'BRL');
  assert v_res ->> 'needs_review' = 'true', 'estorno pede revisão';
  assert (select status = 'estornado' from store.payments where order_id = v_order), 'cobrança estornada';
  assert (select payment_status = 'pago' from store.orders where id = v_order), 'pedido não volta sozinho';

  -- Pago à mão antes do webhook: a cobrança do provedor não fica pendente
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'pago', 'pago', 'pix', 80, 80, 0) returning id into v_paid;
  v_res := store.apply_gateway_payment('mercadopago', v_paid, 'pay-2', 'approved', 80, 'BRL');
  assert v_res ->> 'already' = 'true', 'já estava pago';
  assert not exists (select 1 from store.payments where order_id = v_paid and status <> 'pago'),
    'nenhuma cobrança pendente em pedido pago';

  -- Aprovado para pedido cancelado: falha para devolução manual
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'cancelado', 'pendente', 'pix', 30, 30, 0) returning id into v_canc;
  begin
    perform store.apply_gateway_payment('mercadopago', v_canc, 'pay-3', 'approved', 30, 'BRL');
    assert false, 'cancelado';
  exception when invalid_parameter_value then null;
  end;

  begin
    perform store.apply_gateway_payment('mercadopago', v_order, 'pay-1', 'qualquer', 150, 'BRL');
    assert false, 'situação desconhecida';
  exception when invalid_parameter_value then null;
  end;

  raise notice 'pagamento pelo webhook: ok';
end $$;

\o
rollback;
