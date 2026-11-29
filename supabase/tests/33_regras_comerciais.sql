-- Regras comerciais da fase 2 (migração 20261129020000): alçada de desconto,
-- aceite que gera o pedido, balcão sem caixa obrigatório e pedido a receber
-- que não sai sem pagamento. Cria os próprios dados; transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.act_as(p_user uuid) returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true);
$f$;
create function pg_temp.anon() returns void language sql as $f$
  select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
$f$;

create function pg_temp.proposta(p_by uuid, p_token text, p_desconto numeric) returns uuid language plpgsql as $f$
declare v_id uuid;
begin
  insert into store.quotes (status, title, subtotal, discount_type, discount_value, discount_total, total,
                            valid_until, contact_name, source, public_token, created_by, seller_id)
  values ('rascunho', 'QA regras', 100, 'valor_fixo', p_desconto, p_desconto, 100 - p_desconto,
          store.today_sp() + 10, 'QA', 'admin', p_token, p_by,
          case when (select role from store.profiles where id = p_by) = 'vendedor' then p_by end)
  returning id into v_id;
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price, position)
  values (v_id, '100 adesivos personalizados', 100, 1, 100, 0);
  return v_id;
end $f$;

create function pg_temp.recusa_envio(p_quote uuid, p_trecho text) returns void language plpgsql as $f$
begin
  begin
    update store.quotes set status = 'enviado' where id = p_quote;
  exception when sqlstate '22023' then
    if position(p_trecho in sqlerrm) = 0 then raise exception 'mensagem inesperada: %', sqlerrm; end if;
    return;
  end;
  raise exception 'deveria recusar envio (%)', p_trecho;
end $f$;

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000004a1', 'qa.regras.admin@homolog.local'),
  ('00000000-0000-4000-8000-0000000004a2', 'qa.regras.vendedor@homolog.local'),
  ('00000000-0000-4000-8000-0000000004a3', 'qa.regras.atendente@homolog.local')
on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active) values
  ('00000000-0000-4000-8000-0000000004a1', 'admin', 'QA regras admin', 'qa.regras.admin@homolog.local', true),
  ('00000000-0000-4000-8000-0000000004a2', 'vendedor', 'QA regras vendedor', 'qa.regras.vendedor@homolog.local', true),
  ('00000000-0000-4000-8000-0000000004a3', 'atendente', 'QA regras atendente', 'qa.regras.atendente@homolog.local', true)
on conflict (id) do update set role = excluded.role, active = true;
insert into store.seller_profiles (profile_id, discount_limit_pct)
values ('00000000-0000-4000-8000-0000000004a2', 10)
on conflict (profile_id) do update set discount_limit_pct = 10;

/* ======================= 1. Alçada de desconto ======================= */
do $$
declare
  v_admin uuid := '00000000-0000-4000-8000-0000000004a1';
  v_vend uuid := '00000000-0000-4000-8000-0000000004a2';
  v_aten uuid := '00000000-0000-4000-8000-0000000004a3';
  q uuid;
  r jsonb;
begin
  -- Dentro do limite (10%): envia.
  q := pg_temp.proposta(v_vend, 'qa-regras-1', 10);
  update store.quotes set status = 'enviado' where id = q;

  -- Acima do limite: recusa até o admin aprovar.
  q := pg_temp.proposta(v_vend, 'qa-regras-2', 15);
  perform pg_temp.recusa_envio(q, 'acima do seu limite de 10');

  perform pg_temp.act_as(v_vend);
  r := store.request_quote_discount_approval(q, 'cliente fiel');
  assert (r->>'needed')::boolean, '1: pedido de aprovação registrado';
  assert exists (select 1 from store.notifications where profile_id = v_admin and event = 'orcamento_desconto_solicitado'),
    '1: admin avisado';
  begin
    perform store.approve_quote_discount(q);
    raise exception '1: vendedor não aprova';
  exception when sqlstate '42501' then null;
  end;

  perform pg_temp.act_as(v_admin);
  perform store.approve_quote_discount(q);
  update store.quotes set status = 'enviado' where id = q;
  assert (select status from store.quotes where id = q) = 'enviado', '1: enviado após aprovação';

  -- Aumentar o desconto depois da aprovação exige nova aprovação.
  update store.quotes set status = 'em_negociacao' where id = q;
  update store.quotes set discount_value = 20, discount_total = 20, total = 80 where id = q;
  perform pg_temp.recusa_envio(q, 'acima do seu limite');

  -- Sem limite cadastrado (atendente): qualquer desconto pede aprovação.
  q := pg_temp.proposta(v_aten, 'qa-regras-3', 5);
  perform pg_temp.recusa_envio(q, 'limite de 0');

  -- Admin não tem limite.
  q := pg_temp.proposta(v_admin, 'qa-regras-4', 50);
  update store.quotes set status = 'enviado' where id = q;
  raise notice 'alçada de desconto: ok';
end $$;

/* =================== 2. Aceite pelo link gera o pedido =================== */
do $$
declare
  v_vend uuid := '00000000-0000-4000-8000-0000000004a2';
  q uuid;
  r jsonb;
  v_order store.orders%rowtype;
begin
  q := pg_temp.proposta(v_vend, 'qa-regras-5', 0);
  update store.quotes set status = 'enviado' where id = q;

  perform pg_temp.anon();
  r := store.respond_public_quote('qa-regras-5', 'aprovado', 'Pode produzir');
  assert (r->>'ok')::boolean and r->>'status' = 'convertido' and r->>'order_number' is not null, '2: aceite convertido';
  select * into v_order from store.orders where quote_id = q;
  assert v_order.total = 100 and v_order.created_by = v_vend and v_order.status = 'aguardando_pagamento',
    '2: pedido com valor da proposta, em nome do emissor, aguardando pagamento';
  assert (select status from store.quotes where id = q) = 'convertido', '2: orçamento convertido';
  assert (select count(*) from store.orders where quote_id = q) = 1, '2: um pedido';
  assert coalesce(current_setting('request.jwt.claim.sub', true), '') = '', '2: sessão anônima restaurada';

  -- Sem emissor ativo: o aceite fica registrado e a conversão fica pendente.
  q := pg_temp.proposta(v_vend, 'qa-regras-6', 0);
  update store.quotes set status = 'enviado' where id = q;
  update store.quotes set created_by = null, seller_id = null where id = q;
  r := store.respond_public_quote('qa-regras-6', 'aprovado');
  assert (r->>'ok')::boolean and r->>'status' = 'aprovado', '2: aceite sem emissor';
  assert exists (select 1 from store.quote_history where quote_id = q and action = 'conversao_pendente'),
    '2: conversão pendente registrada';
  raise notice 'aceite gera pedido: ok';
end $$;

/* ====== 3. Balcão sem caixa e 4. pedido a receber não sai sem pagamento ====== */
do $$
declare
  v_admin uuid := '00000000-0000-4000-8000-0000000004a1';
  v_aten uuid := '00000000-0000-4000-8000-0000000004a3';
  v_sem_caixa jsonb;
  v_com_caixa jsonb;
  v_receber jsonb;
  v_faturado jsonb;
  v_itens jsonb := '[{"product_name":"Cartão avulso","quantity":1,"unit_price":40,"base_price":40}]';
begin
  perform pg_temp.act_as(v_aten);
  delete from store.cash_sessions where operator_id = v_aten;

  v_sem_caixa := store.create_order(jsonb_build_object(
    'status','pago','payment_status','pago','payment_method','dinheiro','subtotal',40,'total',40,
    'shipping_method','retirada','source','balcao','create_production',true), v_itens, 'qa-regras-balcao-1');
  assert v_sem_caixa->>'id' is not null, '3: venda recebida sem caixa';
  assert not exists (select 1 from store.cash_movements where order_id = (v_sem_caixa->>'id')::uuid),
    '3: sem caixa, sem movimento';

  insert into store.cash_sessions (operator_id, opening_amount) values (v_aten, 50);
  v_com_caixa := store.create_order(jsonb_build_object(
    'status','pago','payment_status','pago','payment_method','dinheiro','subtotal',40,'total',40,
    'shipping_method','retirada','source','balcao','create_production',true), v_itens, 'qa-regras-balcao-2');
  assert exists (select 1 from store.cash_movements where order_id = (v_com_caixa->>'id')::uuid),
    '3: com caixa, entra no caixa';

  -- A receber: não sai sem pagamento.
  v_receber := store.create_order(jsonb_build_object(
    'status','aguardando_pagamento','payment_status','pendente','payment_method','dinheiro','subtotal',40,'total',40,
    'shipping_method','retirada','source','balcao','create_production',false), v_itens, 'qa-regras-balcao-3');
  perform pg_temp.act_as(v_admin);
  begin
    perform store.update_order_status((v_receber->>'id')::uuid, 'entregue', null);
    raise exception '4: deveria recusar entrega sem pagamento';
  exception when sqlstate '22023' then null;
  end;
  perform store.update_order_status((v_receber->>'id')::uuid, 'pronto_retirada', null);

  perform store.confirm_order_payment((v_receber->>'id')::uuid, 'pago no balcão');
  perform store.update_order_status((v_receber->>'id')::uuid, 'entregue', null);
  assert (select status from store.orders where id = (v_receber->>'id')::uuid) = 'entregue', '4: entregue depois de pago';

  -- Faturado (venda a prazo aprovada para revenda) pode sair. O checkout só
  -- aceita faturado do revendedor titular; aqui o pedido é marcado direto.
  perform pg_temp.act_as(v_aten);
  v_faturado := store.create_order(jsonb_build_object(
    'status','aguardando_pagamento','payment_status','pendente','payment_method','dinheiro','subtotal',40,'total',40,
    'shipping_method','retirada','source','balcao','create_production',false), v_itens, 'qa-regras-balcao-4');
  update store.orders set payment_method = 'faturado' where id = (v_faturado->>'id')::uuid;
  perform pg_temp.act_as(v_admin);
  perform store.update_order_status((v_faturado->>'id')::uuid, 'entregue', null);
  raise notice 'balcão e saída do pedido: ok';
end $$;

\o
select 'ok 33_regras_comerciais';
rollback;
