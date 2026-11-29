-- Jornada comercial no banco: pedido do checkout (store.create_order_as), cupom,
-- crédito, limite faturado, orçamento até virar pedido pago, e o que cada perfil
-- enxerga. Complementa 27 (pagamento/envio/situação do orçamento) e 80
-- (cancelamento). Transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.act_as(p_user uuid) returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true),
         set_config('app.trusted_order', '', true);
$f$;

create function pg_temp.order_json(p_profile uuid, p_extra jsonb default '{}') returns jsonb language sql as $f$
  select jsonb_build_object(
    'profile_id', p_profile, 'created_by', p_profile, 'status', 'aguardando_pagamento',
    'payment_status', 'pendente', 'payment_method', 'pix', 'subtotal', 200,
    'discount_total', 0, 'coupon_discount', 0, 'shipping_cost', 25, 'total', 225,
    'credit_used', 0, 'shipping_method', 'correios', 'source', 'loja', 'create_production', false
  ) || p_extra;
$f$;

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000029a1', 'qa.j.admin@homolog.local'),
  ('00000000-0000-4000-8000-0000000029a2', 'qa.j.cliente@homolog.local'),
  ('00000000-0000-4000-8000-0000000029a3', 'qa.j.revenda@homolog.local'),
  ('00000000-0000-4000-8000-0000000029a4', 'qa.j.outro@homolog.local'),
  ('00000000-0000-4000-8000-0000000029a5', 'qa.j.vendedor@homolog.local')
on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active) values
  ('00000000-0000-4000-8000-0000000029a1', 'admin', 'QA admin', 'qa.j.admin@homolog.local', true),
  ('00000000-0000-4000-8000-0000000029a2', 'cliente', 'QA cliente', 'qa.j.cliente@homolog.local', true),
  ('00000000-0000-4000-8000-0000000029a3', 'revendedor', 'QA revenda', 'qa.j.revenda@homolog.local', true),
  ('00000000-0000-4000-8000-0000000029a4', 'cliente', 'QA outro', 'qa.j.outro@homolog.local', true),
  ('00000000-0000-4000-8000-0000000029a5', 'vendedor', 'QA vendedor', 'qa.j.vendedor@homolog.local', true)
on conflict (id) do update set role = excluded.role, active = true;
-- Alçada de desconto (20261129020000): o desconto de 5% da jornada cabe no limite.
insert into store.seller_profiles (profile_id, discount_limit_pct)
values ('00000000-0000-4000-8000-0000000029a5', 10)
on conflict (profile_id) do update set discount_limit_pct = 10;

insert into store.products (id, name, sku, slug, active, min_quantity, max_quantity, base_price)
values ('00000000-0000-4000-8000-0000000029b1', 'QA Cartão', 'QA-J-CARTAO', 'qa-j-cartao', true, 100, 5000, 1);

insert into store.coupons (id, code, discount_type, discount_value, active, per_customer_limit)
values ('00000000-0000-4000-8000-0000000029c1', 'QAJORNADA', 'percentual', 10, true, 1),
       ('00000000-0000-4000-8000-0000000029c2', 'QAVENCIDO', 'percentual', 10, true, 1);
update store.coupons set valid_to = now() - interval '1 day' where code = 'QAVENCIDO';

-- Crédito de 80 para o cliente (lançamento, não UPDATE direto do saldo).
insert into store.credits (profile_id, type, amount, reason, created_by)
values ('00000000-0000-4000-8000-0000000029a2', 'credito', 80, 'QA saldo inicial', '00000000-0000-4000-8000-0000000029a1');

/* ===================== 1. Pedido pelo checkout do servidor ===================== */
do $$
declare
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000029a2';
  v_outro constant uuid := '00000000-0000-4000-8000-0000000029a4';
  v_item constant jsonb := jsonb_build_array(jsonb_build_object(
    'product_id', '00000000-0000-4000-8000-0000000029b1', 'product_name', 'QA Cartão',
    'quantity', 500, 'unit_price', 0.4, 'total_price', 200));
  v_res jsonb;
  v_again jsonb;
  v_order store.orders;
  v_before integer;
begin
  -- Cliente não grava pedido direto: só o checkout validado do servidor.
  perform pg_temp.act_as(v_cliente);
  begin
    perform store.create_order(pg_temp.order_json(v_cliente), v_item, 'qa-j-direto-0001');
    assert false, 'cliente não chama create_order direto';
  exception when insufficient_privilege then null;
  end;

  select count(*) into v_before from store.orders;

  -- Totais incoerentes (total diferente de subtotal − desconto + frete − crédito).
  begin
    perform store.create_order_as(v_cliente, pg_temp.order_json(v_cliente, '{"total": 200}'), v_item, 'qa-j-totais-0001');
    assert false, 'totais incoerentes recusados';
  exception when invalid_parameter_value then
    assert sqlerrm like 'Totais do pedido%', sqlerrm;
  end;
  -- Itens que não somam o subtotal.
  begin
    perform store.create_order_as(v_cliente, pg_temp.order_json(v_cliente, '{"subtotal": 150, "total": 175}'), v_item, 'qa-j-totais-0002');
    assert false, 'subtotal diferente dos itens recusado';
  exception when invalid_parameter_value then null;
  end;
  -- Quantidade abaixo do mínimo do produto.
  begin
    perform store.create_order_as(v_cliente, pg_temp.order_json(v_cliente),
      jsonb_build_array(v_item->0 || '{"quantity": 10}'), 'qa-j-minimo-0001');
    assert false, 'quantidade fora do limite recusada';
  exception when invalid_parameter_value then null;
  end;
  -- Pedido em nome de outro cliente.
  begin
    perform store.create_order_as(v_cliente, pg_temp.order_json(v_outro), v_item, 'qa-j-outro-00001');
    assert false, 'pedido para outro perfil recusado';
  exception when insufficient_privilege then null;
  end;
  -- Cupom vencido.
  begin
    perform store.create_order_as(v_cliente,
      pg_temp.order_json(v_cliente, '{"coupon_code": "QAVENCIDO", "coupon_discount": 20, "discount_total": 20, "total": 205}'),
      v_item, 'qa-j-cupom-00001');
    assert false, 'cupom vencido recusado';
  exception when invalid_parameter_value then
    assert sqlerrm = 'Cupom indisponível.', sqlerrm;
  end;
  -- Crédito acima do saldo (80).
  begin
    perform store.create_order_as(v_cliente,
      pg_temp.order_json(v_cliente, '{"credit_used": 100, "total": 125}'), v_item, 'qa-j-credito-0001');
    assert false, 'crédito acima do saldo recusado';
  exception when others then
    assert sqlerrm like 'Saldo de crédito insuficiente%', sqlerrm;
  end;
  assert (select count(*) from store.orders) = v_before, 'nenhuma tentativa recusada deixou pedido';
  assert (select credit_balance from store.profiles where id = v_cliente) = 80, 'saldo intacto';

  -- Pedido válido: 200 − cupom 20 + frete 25 − crédito 50 = 155.
  v_res := store.create_order_as(v_cliente, pg_temp.order_json(v_cliente,
    '{"coupon_code": "QAJORNADA", "coupon_discount": 20, "discount_total": 20, "credit_used": 50, "total": 155}'),
    v_item, 'qa-j-pedido-00001');
  select * into v_order from store.orders where id = (v_res->>'id')::uuid;
  assert v_order.total = 155 and v_order.credit_used = 50 and v_order.coupon_discount = 20, 'totais gravados';
  assert v_order.status = 'aguardando_pagamento' and v_order.payment_status = 'pendente', 'aguarda pagamento';
  assert (select count(*) from store.order_items where order_id = v_order.id) = 1, 'item gravado';
  assert (select credit_balance from store.profiles where id = v_cliente) = 30, 'crédito debitado';
  assert exists (select 1 from store.payments where order_id = v_order.id and method = 'credito_interno'
                 and status = 'pago' and amount = 50), 'parte em crédito já paga';
  assert exists (select 1 from store.payments where order_id = v_order.id and method = 'pix'
                 and status = 'pendente' and amount = 155), 'cobrança do restante';
  assert (select amount from store.finance_entries where order_id = v_order.id and type = 'receber') = 205,
    'conta a receber = total + crédito';
  assert exists (select 1 from store.coupon_uses where order_id = v_order.id and discount_amount = 20), 'uso do cupom';

  -- Reenvio da mesma compra devolve o mesmo pedido, sem cobrar de novo.
  v_again := store.create_order_as(v_cliente, pg_temp.order_json(v_cliente,
    '{"coupon_code": "QAJORNADA", "coupon_discount": 20, "discount_total": 20, "credit_used": 50, "total": 155}'),
    v_item, 'qa-j-pedido-00001');
  assert (v_again->>'id')::uuid = v_order.id and (v_again->>'reused')::boolean, 'idempotente';
  assert (select credit_balance from store.profiles where id = v_cliente) = 30, 'sem débito duplicado';

  -- O cupom de uso único não vale numa segunda compra.
  begin
    perform store.create_order_as(v_cliente, pg_temp.order_json(v_cliente,
      '{"coupon_code": "QAJORNADA", "coupon_discount": 20, "discount_total": 20, "total": 205}'),
      v_item, 'qa-j-pedido-00002');
    assert false, 'limite do cupom por cliente';
  exception when invalid_parameter_value then
    assert sqlerrm like 'Limite de uso deste cupom%', sqlerrm;
  end;

  -- Pagamento confirmado pela equipe e cancelamento: o crédito volta.
  perform pg_temp.act_as('00000000-0000-4000-8000-0000000029a1');
  perform store.confirm_order_payment(v_order.id, null);
  assert (select payment_status = 'pago' and status = 'pago' from store.orders where id = v_order.id), 'pago';
  assert (select status from store.finance_entries where order_id = v_order.id and type = 'receber') = 'pago',
    'financeiro baixado';
end;
$$;

/* ====================== 2. Pedido pago só com crédito ====================== */
do $$
declare
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000029a2';
  v_res jsonb;
begin
  -- Saldo 30 cobre um pedido de 30: nasce pago, sem cobrança pendente.
  v_res := store.create_order_as(v_cliente, pg_temp.order_json(v_cliente,
    '{"subtotal": 30, "shipping_cost": 0, "credit_used": 30, "total": 0, "status": "pago", "payment_status": "pago", "payment_method": "credito_interno", "shipping_method": "retirada"}'),
    jsonb_build_array(jsonb_build_object('product_id', '00000000-0000-4000-8000-0000000029b1',
      'product_name', 'QA Cartão', 'quantity', 100, 'unit_price', 0.3, 'total_price', 30)),
    'qa-j-so-credito-001');
  assert (select status = 'pago' and payment_status = 'pago' and total = 0 from store.orders where id = (v_res->>'id')::uuid),
    'pedido pago só com crédito';
  assert not exists (select 1 from store.payments where order_id = (v_res->>'id')::uuid and status = 'pendente'),
    'sem cobrança pendente';
  assert (select credit_balance from store.profiles where id = v_cliente) = 0, 'saldo zerado';

  -- Pedido pago: o cliente não cancela sozinho (regra confirmada em 28/11/2026);
  -- só a equipe. Cancelado pela equipe antes da produção, o crédito volta.
  perform pg_temp.act_as(v_cliente);
  begin
    perform store.cancel_order((v_res->>'id')::uuid, 'Desisti da compra');
    assert false, 'cliente não cancela pedido pago';
  exception when others then
    assert sqlerrm like '%já entrou em produção%', 'recusa ao cliente, veio: ' || sqlerrm;
  end;
  assert (select status <> 'cancelado' from store.orders where id = (v_res->>'id')::uuid), 'segue ativo';

  perform pg_temp.act_as('00000000-0000-4000-8000-0000000029a1');
  perform store.cancel_order((v_res->>'id')::uuid, 'Cliente desistiu (pedido pago)');
  assert (select status = 'cancelado' from store.orders where id = (v_res->>'id')::uuid), 'equipe cancela';
  assert (select credit_balance from store.profiles where id = v_cliente) = 30, 'crédito devolvido no cancelamento';
end;
$$;

/* ============================ 3. Compra faturada ============================ */
do $$
declare
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000029a2';
  v_revenda constant uuid := '00000000-0000-4000-8000-0000000029a3';
  v_item constant jsonb := jsonb_build_array(jsonb_build_object(
    'product_id', '00000000-0000-4000-8000-0000000029b1', 'product_name', 'QA Cartão',
    'quantity', 500, 'unit_price', 0.4, 'total_price', 200));
  v_res jsonb;
begin
  -- Faturado é só do revendedor aprovado.
  begin
    perform store.create_order_as(v_cliente, pg_temp.order_json(v_cliente, '{"payment_method": "faturado"}'),
      v_item, 'qa-j-faturado-001');
    assert false, 'cliente não compra faturado';
  exception when insufficient_privilege then null;
  end;

  -- Comissão > 0 é exigida por store.create_order para pedido de revendedor.
  insert into store.reseller_profiles (profile_id, approved, credit_limit, credit_used, commission_pct)
  values (v_revenda, true, 300, 0, 10)
  on conflict (profile_id) do update set approved = true, credit_limit = 300, credit_used = 0, commission_pct = 10;

  v_res := store.create_order_as(v_revenda, pg_temp.order_json(v_revenda,
    '{"payment_method": "faturado", "status": "pedido_recebido", "source": "revendedor"}')
    || jsonb_build_object('reseller_id', v_revenda), v_item, 'qa-j-faturado-002');
  assert (select credit_used from store.reseller_profiles where profile_id = v_revenda) = 225, 'limite reservado';

  -- Segundo pedido de 225 passaria do limite de 300.
  begin
    perform store.create_order_as(v_revenda, pg_temp.order_json(v_revenda,
      '{"payment_method": "faturado", "status": "pedido_recebido", "source": "revendedor"}')
      || jsonb_build_object('reseller_id', v_revenda), v_item, 'qa-j-faturado-003');
    assert false, 'limite faturado insuficiente';
  exception when invalid_parameter_value then
    assert sqlerrm like 'Limite faturado insuficiente%', sqlerrm;
  end;
end;
$$;

/* ================== 4. Orçamento: criação até pedido pago ================== */
do $$
declare
  v_admin constant uuid := '00000000-0000-4000-8000-0000000029a1';
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000029a2';
  v_vendedor constant uuid := '00000000-0000-4000-8000-0000000029a5';
  v_customer uuid;
  v_quote jsonb;
  v_order jsonb;
  v_again jsonb;
begin
  insert into store.customers (name, profile_id, seller_id, customer_type, email)
  values ('QA cliente jornada', v_cliente, v_vendedor, 'pf', 'qa.j.cliente@homolog.local')
  returning id into v_customer;

  -- Cliente não monta orçamento pela equipe.
  perform pg_temp.act_as(v_cliente);
  begin
    perform store.create_quote(jsonb_build_object('customer_id', v_customer),
      jsonb_build_array(jsonb_build_object('description', 'Cartão', 'quantity', 500, 'unit_price', 0.4)),
      'qa-j-orcamento-c01');
    assert false, 'cliente não usa create_quote';
  exception when insufficient_privilege then null;
  end;

  -- Vendedor da carteira cria: subtotal 200 − desconto 10 + frete 15 = 205.
  perform pg_temp.act_as(v_vendedor);
  v_quote := store.create_quote(
    jsonb_build_object('customer_id', v_customer, 'profile_id', v_cliente, 'discount_total', 10, 'shipping_cost', 15,
                       'valid_until', (current_date + 10)::text),
    jsonb_build_array(jsonb_build_object('product_id', '00000000-0000-4000-8000-0000000029b1',
      'description', 'Cartão 500 un.', 'quantity', 500, 'unit_price', 0.4)),
    'qa-j-orcamento-001');
  assert (select status = 'rascunho' and total = 205 from store.quotes where id = (v_quote->>'id')::uuid), 'rascunho com total';

  -- Desconto maior que o subtotal é recusado.
  begin
    perform store.create_quote(jsonb_build_object('customer_id', v_customer, 'discount_total', 500),
      jsonb_build_array(jsonb_build_object('description', 'Cartão', 'quantity', 500, 'unit_price', 0.4)),
      'qa-j-orcamento-002');
    assert false, 'desconto acima do subtotal';
  exception when invalid_parameter_value then null;
  end;

  -- Rascunho não vira pedido.
  begin
    perform store.convert_quote_to_order((v_quote->>'id')::uuid);
    assert false, 'rascunho não converte';
  exception when invalid_parameter_value then null;
  end;

  perform store.change_quote_status((v_quote->>'id')::uuid, 'enviado', null);
  perform pg_temp.act_as(v_cliente);
  perform store.change_quote_status((v_quote->>'id')::uuid, 'aprovado', null);

  -- Outro cliente não converte o orçamento.
  perform pg_temp.act_as('00000000-0000-4000-8000-0000000029a4');
  begin
    perform store.convert_quote_to_order((v_quote->>'id')::uuid);
    assert false, 'outro cliente não converte';
  exception when insufficient_privilege then null;
  end;

  perform pg_temp.act_as(v_vendedor);
  v_order := store.convert_quote_to_order((v_quote->>'id')::uuid);
  assert (select total = 205 and subtotal = 200 and discount_total = 10 and shipping_cost = 15
                 and status = 'aguardando_pagamento' and quote_id = (v_quote->>'id')::uuid
            from store.orders where id = (v_order->>'id')::uuid), 'pedido com os valores do orçamento';
  assert (select status = 'convertido' and converted_order_id = (v_order->>'id')::uuid
            from store.quotes where id = (v_quote->>'id')::uuid), 'orçamento convertido';
  v_again := store.convert_quote_to_order((v_quote->>'id')::uuid);
  assert (v_again->>'id') = (v_order->>'id'), 'converter de novo devolve o mesmo pedido';
  assert (select count(*) from store.orders where quote_id = (v_quote->>'id')::uuid) = 1, 'um pedido só';

  perform pg_temp.act_as(v_admin);
  perform store.confirm_order_payment((v_order->>'id')::uuid, 'Pix conferido');
  assert (select status = 'pago' from store.orders where id = (v_order->>'id')::uuid), 'orçamento virou pedido pago';
end;
$$;

/* ===================== 5. O que cada perfil enxerga (RLS) ===================== */
create temp table qa_visto (perfil text, pedidos_proprios int, pedidos_alheios int, orcamentos int, cupons int);
grant all on qa_visto to authenticated, anon;

do $$
declare
  v_cliente constant uuid := '00000000-0000-4000-8000-0000000029a2';
begin
  -- Pedido de outro cliente para conferir isolamento.
  insert into store.orders (profile_id, status, payment_status, payment_method, subtotal, total)
  values ('00000000-0000-4000-8000-0000000029a4', 'aguardando_pagamento', 'pendente', 'pix', 10, 10);
end;
$$;

create function pg_temp.olhar(p_perfil text) returns void language sql as $f$
  insert into qa_visto values (
    p_perfil,
    (select count(*) from store.orders where profile_id = '00000000-0000-4000-8000-0000000029a2'),
    (select count(*) from store.orders where profile_id = '00000000-0000-4000-8000-0000000029a4'),
    (select count(*) from store.quotes q join store.customers c on c.id = q.customer_id where c.name = 'QA cliente jornada'),
    (select count(*) from store.coupons where code like 'QA%')
  );
$f$;

select pg_temp.act_as('00000000-0000-4000-8000-0000000029a2');
set local role authenticated;
select pg_temp.olhar('cliente');
reset role;
select pg_temp.act_as('00000000-0000-4000-8000-0000000029a5');
set local role authenticated;
select pg_temp.olhar('vendedor');
reset role;
select pg_temp.act_as('00000000-0000-4000-8000-0000000029a1');
set local role authenticated;
select pg_temp.olhar('admin');
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true), set_config('request.jwt.claim.sub', '', true);
set local role anon;
select pg_temp.olhar('visitante');
reset role;

do $$
declare r record;
begin
  for r in select * from qa_visto loop
    raise notice '%', row_to_json(r);
  end loop;
  -- Cliente: os próprios pedidos (3) e orçamento; nada de outro cliente; nenhum cupom.
  assert (select pedidos_proprios = 3 and pedidos_alheios = 0 and orcamentos = 1 and cupons = 0
            from qa_visto where perfil = 'cliente'), 'cliente vê só o que é dele';
  -- Vendedor: a carteira dele (orçamento e pedidos do cliente), não o pedido de fora da carteira.
  assert (select orcamentos = 1 and pedidos_alheios = 0 from qa_visto where perfil = 'vendedor'), 'vendedor vê a carteira';
  -- Admin vê tudo.
  assert (select pedidos_proprios = 3 and pedidos_alheios = 1 and orcamentos = 1 and cupons = 2
            from qa_visto where perfil = 'admin'), 'admin vê tudo';
  -- Visitante não vê nada.
  assert (select pedidos_proprios + pedidos_alheios + orcamentos + cupons = 0
            from qa_visto where perfil = 'visitante'), 'visitante não vê nada';
end;
$$;

\o
select 'ok: 29_jornada_checkout_orcamento' as resultado;
rollback;
