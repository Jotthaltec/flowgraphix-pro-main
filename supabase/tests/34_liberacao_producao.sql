-- Liberação para produção (migração 20261130010000): entrada 0/50/100%, arte
-- aprovada ou dispensada, aprovação registrada pela equipe, pagamento parcial e
-- trava de produção. Cria os próprios dados; transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.act_as(p_user uuid) returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true);
$f$;

create function pg_temp.pedido(p_key text, p_itens integer default 1, p_source text default 'vendedor')
returns uuid language plpgsql as $f$
declare v_itens jsonb := '[]'; i integer;
begin
  for i in 1..p_itens loop
    v_itens := v_itens || jsonb_build_array(jsonb_build_object(
      'product_name', 'Item QA ' || i, 'quantity', 1, 'unit_price', 100 / p_itens, 'base_price', 100 / p_itens));
  end loop;
  return (store.create_order(jsonb_build_object(
    'profile_id', '00000000-0000-4000-8000-0000000005c1',
    'status', 'aguardando_pagamento', 'payment_status', 'pendente', 'payment_method', 'pix',
    'subtotal', 100, 'total', 100, 'shipping_method', 'retirada', 'source', p_source,
    'create_production', false), v_itens, p_key)->>'id')::uuid;
end $f$;

create function pg_temp.recusa(p_sql text, p_code text, p_trecho text default '') returns void
language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlstate <> p_code or position(p_trecho in sqlerrm) = 0 then
      raise exception 'esperava % "%", veio % "%"', p_code, p_trecho, sqlstate, sqlerrm;
    end if;
    return;
  end;
  raise exception 'deveria recusar: %', p_sql;
end $f$;

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000005a1', 'qa.lib.admin@homolog.local'),
  ('00000000-0000-4000-8000-0000000005a2', 'qa.lib.vendedor@homolog.local'),
  ('00000000-0000-4000-8000-0000000005c1', 'qa.lib.cliente@homolog.local')
on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active) values
  ('00000000-0000-4000-8000-0000000005a1', 'admin', 'QA lib admin', 'qa.lib.admin@homolog.local', true),
  ('00000000-0000-4000-8000-0000000005a2', 'vendedor', 'QA lib vendedor', 'qa.lib.vendedor@homolog.local', true),
  ('00000000-0000-4000-8000-0000000005c1', 'cliente', 'QA lib cliente', 'qa.lib.cliente@homolog.local', true)
on conflict (id) do update set role = excluded.role, active = true;
insert into store.seller_profiles (profile_id, discount_limit_pct) values ('00000000-0000-4000-8000-0000000005a2', 10)
on conflict (profile_id) do update set can_waive_deposit = false;

/* ============ 1. Entrada 50%, aprovação pela equipe, pagamento parcial ============ */
do $$
declare
  v_admin uuid := '00000000-0000-4000-8000-0000000005a1';
  v_vend uuid := '00000000-0000-4000-8000-0000000005a2';
  o uuid;
  r jsonb;
  v_item uuid;
begin
  perform pg_temp.act_as(v_vend);
  o := pg_temp.pedido('qa-lib-pedido-1');
  assert (select deposit_pct from store.orders where id = o) = 50, '1: venda interna nasce com 50%';

  -- Sem arte: não entra em produção, nem por status nem por OP direta.
  perform pg_temp.recusa(format('select store.update_order_status(%L, ''aprovado_producao'', null)', o),
                         '22023', 'sem arte aprovada');
  perform pg_temp.act_as(v_admin);
  select id into v_item from store.order_items where order_id = o;
  perform pg_temp.recusa(format('insert into store.production_orders (order_id, order_item_id, product_name, quantity) values (%L, %L, ''x'', 1)', o, v_item),
                         '22023', 'sem arte');

  -- Equipe registra aprovação: exige nota de como o cliente aprovou.
  perform pg_temp.act_as(v_vend);
  perform pg_temp.recusa(format('insert into store.art_approvals (order_id, status) values (%L, ''aprovada'')', o),
                         '22023', 'como o cliente respondeu');
  insert into store.art_approvals (order_id, status, comment, decided_by_name)
  values (o, 'aprovada', 'Aprovou pelo WhatsApp em 29/11', 'nome forjado');
  assert (select on_behalf and decided_by = v_vend and decided_by_name = 'QA lib vendedor'
            from store.art_approvals where order_id = o), '1: aprovação em nome do cliente, com quem registrou';
  assert (select status from store.orders where id = o) = 'aguardando_pagamento', '1: arte ok, aguarda entrada';
  assert not exists (select 1 from store.production_orders where order_id = o), '1: sem OP antes da entrada';

  -- Entrada parcial abaixo de 50%: continua bloqueado.
  r := store.register_order_payment(o, 30, 'pix', 'sinal');
  assert (r->>'partial')::boolean and not (r->>'released')::boolean, '1: 30% não libera';
  perform pg_temp.recusa(format('select store.register_order_payment(%L, 80)', o), '22023', 'saldo em aberto');

  -- Completa 50%: libera e cria a OP.
  r := store.register_order_payment(o, 20, 'pix', 'complemento do sinal');
  assert (r->>'released')::boolean, '1: 50% libera';
  assert (select status from store.orders where id = o) = 'aprovado_producao', '1: aprovado para produção';
  assert exists (select 1 from store.production_orders where order_id = o), '1: OP criada';
  assert (select payment_status from store.orders where id = o) = 'processando', '1: pago parcialmente';
  r := store.order_release_status(o);
  assert (r->>'amount_paid')::numeric = 50 and (r->>'amount_open')::numeric = 50, '1: situação 50/50';

  -- Saída continua exigindo 100%.
  perform pg_temp.act_as(v_admin);
  perform pg_temp.recusa(format('select store.update_order_status(%L, ''entregue'', null)', o), '22023', 'sem pagamento');

  -- Saldo quita sem contar em dobro.
  r := store.register_order_payment(o, 50, 'dinheiro', 'saldo na retirada');
  assert (select payment_status from store.orders where id = o) = 'pago', '1: quitado';
  assert (select sum(amount) from store.payments where order_id = o and status = 'pago') = 100, '1: soma paga = total';
  perform store.update_order_status(o, 'entregue', null);
  raise notice 'entrada 50%%: ok';
end $$;

/* ============ 2. Arte dispensada + aprovação do cliente, loja 100% ============ */
do $$
declare
  v_admin uuid := '00000000-0000-4000-8000-0000000005a1';
  v_cli uuid := '00000000-0000-4000-8000-0000000005c1';
  o uuid;
  v_i1 uuid;
  v_i2 uuid;
begin
  perform pg_temp.act_as(v_admin);
  o := pg_temp.pedido('qa-lib-pedido-2', 2, 'loja');
  assert (select deposit_pct from store.orders where id = o) = 100, '2: loja nasce com 100%';
  perform store.confirm_order_payment(o, 'pago');
  assert (select status from store.orders where id = o) = 'pago', '2: pago, arte pendente';
  select id into v_i1 from store.order_items where order_id = o order by product_name limit 1;
  select id into v_i2 from store.order_items where order_id = o order by product_name desc limit 1;

  -- Cliente aprova o item 1 (sem nota: é o próprio cliente).
  perform pg_temp.act_as(v_cli);
  insert into store.art_approvals (order_id, order_item_id, status) values (o, v_i1, 'aprovada');
  assert not (select on_behalf from store.art_approvals where order_item_id = v_i1), '2: aprovação do próprio cliente';
  assert not exists (select 1 from store.production_orders where order_id = o), '2: item 2 ainda pendente';
  perform pg_temp.recusa(format('select store.waive_item_art(%L, ''x'')', v_i2), '42501');

  perform pg_temp.act_as(v_admin);
  perform pg_temp.recusa(format('select store.waive_item_art(%L, ''  '')', v_i2), '22023', 'por que');
  assert (store.waive_item_art(v_i2, 'Produto sem personalização')->>'released')::boolean, '2: dispensa libera';
  assert (select art_status = 'dispensada' and art_waived_by = v_admin from store.order_items where id = v_i2),
    '2: dispensa registrada';
  assert (select count(*) from store.production_orders where order_id = o) = 2, '2: OPs dos dois itens';

  -- Prova recusada em pedido novo bloqueia a produção.
  o := pg_temp.pedido('qa-lib-pedido-3', 1, 'loja');
  perform store.confirm_order_payment(o, 'pago');
  perform pg_temp.act_as(v_cli);
  insert into store.art_approvals (order_id, status, comment) values (o, 'reprovada', 'Cor errada');
  assert (select status from store.orders where id = o) = 'alteracao_solicitada', '2: recusa pede ajuste';
  perform pg_temp.act_as(v_admin);
  perform pg_temp.recusa(format('select store.update_order_status(%L, ''em_producao'', null)', o), '22023', 'sem arte');
  insert into store.art_approvals (order_id, status, comment) values (o, 'aprovada', 'Nova versão aprovada por telefone');
  assert (select status from store.orders where id = o) = 'aprovado_producao', '2: prova corrigida libera';
  raise notice 'arte dispensada e recusa: ok';
end $$;

/* ============ 3. Entrada 0% só com autorização; proposta herda ============ */
do $$
declare
  v_admin uuid := '00000000-0000-4000-8000-0000000005a1';
  v_vend uuid := '00000000-0000-4000-8000-0000000005a2';
  o uuid;
  q uuid;
  v_ped jsonb;
  v_cust uuid;
begin
  perform pg_temp.act_as(v_vend);
  o := pg_temp.pedido('qa-lib-pedido-4');
  perform pg_temp.recusa(format('select store.set_order_deposit(%L, 0)', o), '42501', 'Entrada 0%');
  perform pg_temp.recusa(format('select store.set_order_deposit(%L, 30)', o), '22023');

  update store.seller_profiles set can_waive_deposit = true where profile_id = v_vend;
  perform store.set_order_deposit(o, 0);
  insert into store.art_approvals (order_id, status, comment) values (o, 'aprovada', 'Aprovou no balcão');
  assert (select status from store.orders where id = o) = 'aprovado_producao', '3: 0% libera só com a arte';
  perform pg_temp.recusa(format('select store.set_order_deposit(%L, 100)', o), '22023', 'já foi liberado');
  update store.seller_profiles set can_waive_deposit = false where profile_id = v_vend;

  -- Proposta: 0% recusado ao vendedor sem autorização; 100% passa para o pedido.
  insert into store.quotes (status, title, subtotal, total, valid_until, contact_name, source, public_token, created_by, deposit_pct)
  values ('rascunho', 'QA lib', 100, 100, store.today_sp() + 5, 'QA', 'admin', 'qa-lib-q1', v_vend, 100)
  returning id into q;
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price, position)
  values (q, 'Item QA', 1, 100, 100, 0);
  perform pg_temp.recusa(format('update store.quotes set deposit_pct = 0 where id = %L', q), '42501');
  update store.quotes set status = 'enviado' where id = q;
  assert (store.get_public_quote('qa-lib-q1')->>'deposit_pct')::int = 100, '3: link mostra a entrada';
  update store.quotes set status = 'aprovado' where id = q;
  v_ped := store.convert_quote_to_order(q);
  assert (select deposit_pct from store.orders where id = (v_ped->>'id')::uuid) = 100, '3: pedido herda 100%';

  -- Proposta criada pelo CRM grava a entrada; sem informar, 50%.
  perform pg_temp.act_as(v_admin);
  insert into store.customers (name, customer_type, created_by) values ('QA lib cliente', 'pf', v_admin)
  returning id into v_cust;
  v_ped := store.create_quote(jsonb_build_object('customer_id', v_cust, 'deposit_pct', 0),
    '[{"description":"Item QA","quantity":1,"unit_price":10}]', 'qa-lib-create-quote-1');
  assert (select deposit_pct from store.quotes where id = (v_ped->>'id')::uuid) = 0, '3: create_quote grava 0%';
  v_ped := store.create_quote(jsonb_build_object('customer_id', v_cust),
    '[{"description":"Item QA","quantity":1,"unit_price":10}]', 'qa-lib-create-quote-2');
  assert (select deposit_pct from store.quotes where id = (v_ped->>'id')::uuid) = 50, '3: create_quote padrão 50%';
  raise notice 'entrada 0%% e proposta: ok';
end $$;

/* ============ 4. Financeiro do CRM e balcão com produção imediata ============ */
do $$
declare
  v_admin uuid := '00000000-0000-4000-8000-0000000005a1';
  o uuid;
  v_bal jsonb;
begin
  perform pg_temp.act_as(v_admin);
  o := pg_temp.pedido('qa-lib-pedido-5');
  perform store.crm_set_order_payment(o, 'entrada_paga');
  assert store.order_amount_paid(o) = 50, '4: entrada paga registra 50%';
  perform store.crm_set_order_payment(o, 'entrada_paga');
  assert store.order_amount_paid(o) = 50, '4: repetir não registra de novo';

  v_bal := store.create_order(jsonb_build_object(
    'status','pago','payment_status','pago','payment_method','dinheiro','subtotal',40,'total',40,
    'shipping_method','retirada','source','balcao','create_production',true),
    '[{"product_name":"Cartão avulso","quantity":1,"unit_price":40,"base_price":40}]', 'qa-lib-balcao-1');
  assert exists (select 1 from store.production_orders where order_id = (v_bal->>'id')::uuid), '4: balcão pago produz';
  assert (select bool_and(art_status = 'dispensada') from store.order_items where order_id = (v_bal->>'id')::uuid),
    '4: prova dispensada no lançamento';
  raise notice 'financeiro e balcão: ok';
end $$;

\o
select 'ok 34_liberacao_producao';
rollback;
