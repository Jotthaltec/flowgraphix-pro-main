-- Operações transacionais (migração 20261003020000): pagamento, envio e situação
-- do orçamento. Transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.act_as(p_user uuid) returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true);
$f$;

-- Falhas forçadas para provar o rollback (ligadas por app.qa_falhar).
create function pg_temp.falhar() returns trigger language plpgsql as $f$
begin
  if current_setting('app.qa_falhar', true) = tg_table_name then
    raise exception 'falha forçada em %', tg_table_name;
  end if;
  return new;
end;
$f$;
create trigger qa_falhar before insert or update on store.finance_entries
  for each row execute function pg_temp.falhar();
create trigger qa_falhar before insert or update on store.shipments
  for each row execute function pg_temp.falhar();

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000002a1', 'qa.op.admin@homolog.local'),
  ('00000000-0000-4000-8000-0000000002a2', 'qa.op.cliente@homolog.local'),
  ('00000000-0000-4000-8000-0000000002a3', 'qa.op.revenda@homolog.local'),
  ('00000000-0000-4000-8000-0000000002a4', 'qa.op.outro@homolog.local')
on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active) values
  ('00000000-0000-4000-8000-0000000002a1', 'admin', 'QA admin', 'qa.op.admin@homolog.local', true),
  ('00000000-0000-4000-8000-0000000002a2', 'cliente', 'QA cliente', 'qa.op.cliente@homolog.local', true),
  ('00000000-0000-4000-8000-0000000002a3', 'revendedor', 'QA revenda', 'qa.op.revenda@homolog.local', true),
  ('00000000-0000-4000-8000-0000000002a4', 'cliente', 'QA outro', 'qa.op.outro@homolog.local', true)
on conflict (id) do update set role = excluded.role, active = true;

/* =========================== 1. Pagamento =========================== */
do $$
declare
  v_admin constant uuid := '00000000-0000-4000-8000-0000000002a1';
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000002a2';
  v_order uuid;
  v_prod uuid;
  v_canc uuid;
  v_res jsonb;
begin
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'aguardando_pagamento', 'pendente', 'pix', 100, 100, 0) returning id into v_order;
  insert into store.payments (order_id, method, status, amount) values (v_order, 'pix', 'pendente', 100);

  -- Sem permissão
  perform pg_temp.act_as(v_cliente);
  begin
    perform store.confirm_order_payment(v_order, null);
    assert false, 'cliente não confirma pagamento';
  exception when insufficient_privilege then null;
  end;

  -- Falha no financeiro: nada fica pela metade
  perform pg_temp.act_as(v_admin);
  perform set_config('app.qa_falhar', 'finance_entries', true);
  begin
    perform store.confirm_order_payment(v_order, null);
    assert false, 'falha no financeiro deveria abortar';
  exception when raise_exception then null;
  end;
  perform set_config('app.qa_falhar', '', true);
  assert (select payment_status = 'pendente' and status = 'aguardando_pagamento' from store.orders where id = v_order),
    'pedido não pode ficar parcialmente pago';
  assert (select status = 'pendente' from store.payments where order_id = v_order), 'cobrança intacta após falha';
  assert not exists (select 1 from store.finance_entries where order_id = v_order), 'sem lançamento após falha';

  -- Sucesso: pedido, cobrança, financeiro, histórico e auditoria juntos
  v_res := store.confirm_order_payment(v_order, 'Pix conferido no extrato');
  assert v_res ->> 'already' = 'false' and v_res ->> 'status' = 'pago', 'confirmação: ' || v_res;
  assert (select payment_status = 'pago' and status = 'pago' from store.orders where id = v_order), 'pedido pago';
  assert (select status = 'pago' and paid_at is not null from store.payments where order_id = v_order), 'cobrança paga';
  assert (select count(*) = 1 from store.finance_entries
          where order_id = v_order and type = 'receber' and status = 'pago'), 'um lançamento pago';
  assert exists (select 1 from store.order_status_history
                 where order_id = v_order and to_status = 'pago' and note = 'Pix conferido no extrato'),
    'histórico com a observação';
  assert (select count(*) = 1 from store.activity_logs
          where entity_id = v_order::text and action = 'pagamento_confirmado'), 'auditoria';

  -- Repetição: nada muda nem duplica
  v_res := store.confirm_order_payment(v_order, null);
  assert v_res ->> 'already' = 'true', 'segunda confirmação é idempotente';
  assert (select count(*) = 1 from store.finance_entries where order_id = v_order), 'financeiro sem duplicar';
  assert (select count(*) = 1 from store.activity_logs
          where entity_id = v_order::text and action = 'pagamento_confirmado'), 'auditoria sem duplicar';

  -- Pedido adiante mantém a situação; cancelado recusa
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'em_producao', 'pendente', 'boleto', 50, 50, 0) returning id into v_prod;
  v_res := store.confirm_order_payment(v_prod, null);
  assert (select status = 'em_producao' and payment_status = 'pago' from store.orders where id = v_prod),
    'pedido em produção não volta para pago';

  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total, shipping_cost)
  values (v_cliente, 'cancelado', 'pendente', 'pix', 10, 10, 0) returning id into v_canc;
  begin
    perform store.confirm_order_payment(v_canc, null);
    assert false, 'cancelado não recebe pagamento';
  exception when invalid_parameter_value then null;
  end;

  begin
    perform store.confirm_order_payment(gen_random_uuid(), null);
    assert false, 'pedido inexistente';
  exception when no_data_found then null;
  end;

  -- Financeiro do CRM usa o mesmo caminho
  update store.orders set status = 'aguardando_pagamento', payment_status = 'pendente' where id = v_prod;
  perform store.crm_set_order_payment(v_prod, 'pago');
  assert (select status = 'pago' and payment_status = 'pago' from store.orders where id = v_prod),
    'crm_set_order_payment delega para confirm_order_payment';

  raise notice 'pagamento: ok';
end $$;

/* ============================ 2. Envio ============================ */
do $$
declare
  v_admin constant uuid := '00000000-0000-4000-8000-0000000002a1';
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000002a2';
  v_order uuid;
  v_res jsonb;
  s store.shipments%rowtype;
begin
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total,
                            shipping_cost, shipping_method)
  values (v_cliente, 'embalagem', 'pago', 'pix', 100, 120, 20, 'correios_sedex') returning id into v_order;

  perform pg_temp.act_as(v_cliente);
  begin
    perform store.set_order_shipment(v_order, 'BR1', 'Correios', null);
    assert false, 'cliente não altera envio';
  exception when insufficient_privilege then null;
  end;

  perform pg_temp.act_as(v_admin);

  -- Falha ao gravar o envio: o pedido não fica com o código pela metade
  perform set_config('app.qa_falhar', 'shipments', true);
  begin
    perform store.set_order_shipment(v_order, 'BR1', 'Correios', null);
    assert false, 'falha no envio deveria abortar';
  exception when raise_exception then null;
  end;
  perform set_config('app.qa_falhar', '', true);
  assert (select tracking_code is null from store.orders where id = v_order), 'pedido sem código após falha';
  assert not exists (select 1 from store.shipments where order_id = v_order), 'sem envio após falha';

  -- Inclusão
  v_res := store.set_order_shipment(v_order, ' BR123 ', 'Correios', 'https://rastreio.exemplo/BR123');
  assert v_res ->> 'changed' = 'true', 'inclusão muda';
  select * into s from store.shipments where order_id = v_order;
  assert s.tracking_code = 'BR123' and s.carrier = 'Correios' and s.method = 'correios_sedex' and s.cost = 20,
    'envio criado com os dados do pedido';
  assert (select tracking_code = 'BR123' from store.orders where id = v_order), 'código no pedido';

  -- Alteração do código mantendo transportadora e URL (null = manter)
  v_res := store.set_order_shipment(v_order, 'BR999', null, null);
  select * into s from store.shipments where order_id = v_order;
  assert s.tracking_code = 'BR999' and s.carrier = 'Correios' and s.tracking_url is not null,
    'null mantém transportadora e URL';
  assert (select count(*) = 1 from store.shipments where order_id = v_order), 'um envio só';

  -- Repetição: sem mudança e sem auditoria nova
  v_res := store.set_order_shipment(v_order, 'BR999', null, null);
  assert v_res ->> 'changed' = 'false', 'repetição não muda';
  assert (select count(*) = 2 from store.activity_logs
          where entity_id = v_order::text and action = 'envio_atualizado'), 'auditoria só das mudanças';

  -- Vazio limpa
  perform store.set_order_shipment(v_order, 'BR999', '', '');
  select * into s from store.shipments where order_id = v_order;
  assert s.carrier is null and s.tracking_url is null, 'vazio limpa';

  begin
    perform store.set_order_shipment(v_order, 'BR1', null, 'javascript:alert(1)');
    assert false, 'URL inválida';
  exception when invalid_parameter_value then null;
  end;

  raise notice 'envio: ok';
end $$;

/* ======================= 3. Situação do orçamento ======================= */
do $$
declare
  v_admin constant uuid := '00000000-0000-4000-8000-0000000002a1';
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000002a2';
  v_revenda constant uuid := '00000000-0000-4000-8000-0000000002a3';
  v_outro constant uuid := '00000000-0000-4000-8000-0000000002a4';
  v_quote uuid;
  v_old uuid;
  v_res jsonb;
begin
  insert into store.quotes (profile_id, created_by, reseller_id, status, total, valid_until, contact_name)
  values (v_cliente, v_revenda, v_revenda, 'rascunho', 100, store.today_sp() + 10, 'QA cliente')
  returning id into v_quote;
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price)
  values (v_quote, 'Cartão de visita', 100, 1, 100);

  -- Cliente não envia; estranho não mexe
  perform pg_temp.act_as(v_cliente);
  begin
    perform store.change_quote_status(v_quote, 'enviado', null);
    assert false, 'cliente não envia';
  exception when invalid_parameter_value or insufficient_privilege then null;
  end;
  perform pg_temp.act_as(v_outro);
  begin
    perform store.change_quote_status(v_quote, 'enviado', null);
    assert false, 'estranho não altera';
  exception when insufficient_privilege then null;
  end;

  -- Revendedor autor envia; repetir é idempotente
  perform pg_temp.act_as(v_revenda);
  v_res := store.change_quote_status(v_quote, 'enviado', null);
  assert v_res ->> 'changed' = 'true', 'envio do autor';
  v_res := store.change_quote_status(v_quote, 'enviado', null);
  assert v_res ->> 'changed' = 'false', 'reenviar sem mudança é idempotente';
  assert (select count(*) = 1 from store.quote_history where quote_id = v_quote and action = 'enviado'),
    'histórico sem duplicar';

  -- Transição inválida
  begin
    perform store.change_quote_status(v_quote, 'rascunho', null);
    assert false, 'enviado → rascunho não existe';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform store.change_quote_status(v_quote, 'convertido', null);
    assert false, 'convertido só pela conversão';
  exception when invalid_parameter_value then null;
  end;

  -- Cliente aprova e o autor é avisado
  perform pg_temp.act_as(v_cliente);
  v_res := store.change_quote_status(v_quote, 'aprovado', 'Pode produzir');
  assert (select status = 'aprovado' and responded_at is not null from store.quotes where id = v_quote), 'aprovado';
  assert exists (select 1 from store.quote_history
                 where quote_id = v_quote and action = 'aprovado' and note = 'Pode produzir' and actor_id = v_cliente),
    'histórico da resposta';
  assert exists (select 1 from store.notifications where profile_id = v_revenda and event = 'orcamento_aprovado'),
    'autor avisado';

  -- Cliente não reabre aprovado; equipe reabre
  begin
    perform store.change_quote_status(v_quote, 'em_negociacao', null);
    assert false, 'cliente não reabre aprovado';
  exception when insufficient_privilege then null;
  end;
  perform pg_temp.act_as(v_admin);
  perform store.change_quote_status(v_quote, 'em_negociacao', 'Ajustar prazo');

  -- UPDATE direto também respeita a matriz
  begin
    update store.quotes set status = 'rascunho' where id = v_quote;
    assert false, 'update direto fora da matriz';
  exception when invalid_parameter_value then null;
  end;
  begin
    update store.quotes set status = 'convertido' where id = v_quote;
    assert false, 'convertido sem pedido';
  exception when invalid_parameter_value then null;
  end;

  -- Proposta vencida: cliente não responde
  insert into store.quotes (profile_id, created_by, status, total, valid_until)
  values (v_cliente, v_admin, 'enviado', 50, store.today_sp() - 1) returning id into v_old;
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price)
  values (v_old, 'Panfleto', 1000, 0.05, 50);
  perform pg_temp.act_as(v_cliente);
  begin
    perform store.change_quote_status(v_old, 'aprovado', null);
    assert false, 'vencida';
  exception when invalid_parameter_value then null;
  end;

  -- Equipe expira e reenvia
  perform pg_temp.act_as(v_admin);
  perform store.change_quote_status(v_old, 'expirado', null);
  -- Reenviar com a validade vencida é recusado (20261127020000): o cliente
  -- receberia uma proposta a que não pode responder.
  begin
    perform store.change_quote_status(v_old, 'enviado', 'Sem nova validade');
    assert false, 'reenvio com validade vencida';
  exception when invalid_parameter_value then null;
  end;
  update store.quotes set valid_until = store.today_sp() + 15 where id = v_old;
  perform store.change_quote_status(v_old, 'enviado', 'Nova validade');
  assert (select status = 'enviado' from store.quotes where id = v_old), 'expirado → enviado';

  raise notice 'situação do orçamento: ok';
end $$;

\o
rollback;
