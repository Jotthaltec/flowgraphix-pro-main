-- Ciclo da proposta (migração 20261129010000): link público, expiração, aceite
-- congelado e conversão única com o valor da proposta. Cria os próprios dados;
-- transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.act_as(p_user uuid) returns void language sql as $f$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true);
$f$;

create function pg_temp.proposta(p_token text, p_validade date) returns uuid language plpgsql as $f$
declare v_id uuid;
begin
  insert into store.quotes (status, title, subtotal, total, valid_until, contact_name, contact_email,
                            source, public_token, created_by)
  values ('rascunho', 'QA ciclo', 50, 50, p_validade, 'QA', 'qa.ciclo@homolog.local', 'admin', p_token,
          '00000000-0000-4000-8000-0000000003a1')
  returning id into v_id;
  insert into store.quote_items (quote_id, product_id, description, quantity, unit_price, total_price, position)
  values (v_id, '00000000-0000-4000-8000-0000000003b1', '100 adesivos personalizados', 100, 0.5, 50, 0);
  return v_id;
end $f$;

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000003a1', 'qa.ciclo.admin@homolog.local')
on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active) values
  ('00000000-0000-4000-8000-0000000003a1', 'admin', 'QA ciclo admin', 'qa.ciclo.admin@homolog.local', true)
on conflict (id) do update set role = excluded.role, active = true;
insert into store.products (id, sku, name, slug, price_unit, base_price)
values ('00000000-0000-4000-8000-0000000003b1', 'QA-CICLO-ADS', 'Adesivo QA ciclo', 'qa-ciclo-adesivo', 'unidade', 0.5);

do $$
declare
  v_hoje date := store.today_sp();
  q uuid;
  r jsonb;
  v_pedido jsonb;
  v_de_novo jsonb;
begin
  -- 1. Rascunho não abre pelo link.
  q := pg_temp.proposta('qa-ciclo-1', v_hoje + 5);
  assert store.get_public_quote('qa-ciclo-1') is null, '1: rascunho invisível';

  -- 2. Enviada: abre, marca visualizada uma vez e pode ser respondida.
  update store.quotes set status = 'enviado' where id = q;
  r := store.get_public_quote('qa-ciclo-1');
  assert r->>'status' = 'visualizado' and (r->>'can_respond')::boolean, '2: visualizada e respondível';
  perform store.get_public_quote('qa-ciclo-1');
  assert (select count(*) from store.quote_history where quote_id = q and action = 'visualizado') = 1,
    '2: visualização registrada uma vez';

  -- 3. Vale no último dia (data de São Paulo).
  update store.quotes set valid_until = v_hoje where id = q;
  assert (store.get_public_quote('qa-ciclo-1')->>'can_respond')::boolean, '3: último dia ainda vale';

  -- 4. Vencida sem resposta: o link abre em leitura e registra "expirado" uma vez.
  update store.quotes set valid_until = v_hoje - 1 where id = q;
  r := store.get_public_quote('qa-ciclo-1');
  assert r is not null and r->>'status' = 'expirado' and not (r->>'can_respond')::boolean,
    '4: vencida abre em leitura como expirada';
  perform store.get_public_quote('qa-ciclo-1');
  assert (select count(*) from store.quote_history where quote_id = q and action = 'expirado') = 1,
    '4: expiração registrada uma vez';
  assert (store.respond_public_quote('qa-ciclo-1', 'aprovado')->>'ok')::boolean is false,
    '4: vencida não aceita resposta';

  -- 5. Reenvio com validade nova volta a aceitar resposta.
  update store.quotes set valid_until = v_hoje + 7 where id = q;
  update store.quotes set status = 'enviado' where id = q;
  assert (store.get_public_quote('qa-ciclo-1')->>'can_respond')::boolean, '5: reenviada responde';

  -- 6. Aceite pelo link; depois do aceite o link continua abrindo (sem resposta).
  -- Sem emissor, o aceite não vira pedido sozinho (20261129020000): a equipe
  -- converte depois, que é o caso do passo 7.
  update store.quotes set created_by = null where id = q;
  assert (store.respond_public_quote('qa-ciclo-1', 'aprovado')->>'ok')::boolean, '6: aceite';
  update store.quotes set created_by = '00000000-0000-4000-8000-0000000003a1' where id = q;
  r := store.get_public_quote('qa-ciclo-1');
  assert r->>'status' = 'aprovado' and not (r->>'can_respond')::boolean and r->>'responded_at' is not null,
    '6: aprovada abre em leitura';

  -- 7. Aceite congela: catálogo muda e a validade vence antes da conversão.
  update store.products set base_price = 9.99 where id = '00000000-0000-4000-8000-0000000003b1';
  update store.quotes set valid_until = v_hoje - 3 where id = q;
  perform pg_temp.act_as('00000000-0000-4000-8000-0000000003a1');
  v_pedido := store.convert_quote_to_order(q);
  assert (select total from store.orders where id = (v_pedido->>'id')::uuid) = 50, '7: pedido com o valor da proposta';
  assert (select sum(total_price) from store.order_items where order_id = (v_pedido->>'id')::uuid) = 50,
    '7: itens com o valor da proposta';
  assert (select status from store.quotes where id = q) = 'convertido', '7: convertido';

  -- 8. Repetir a conversão devolve o mesmo pedido.
  v_de_novo := store.convert_quote_to_order(q);
  assert v_de_novo->>'id' = v_pedido->>'id' and (v_de_novo->>'reused')::boolean, '8: mesmo pedido';
  assert (select count(*) from store.orders where quote_id = q) = 1, '8: um pedido por proposta';

  -- 9. Convertida também abre pelo link, em leitura.
  r := store.get_public_quote('qa-ciclo-1');
  assert r->>'status' = 'convertido' and not (r->>'can_respond')::boolean, '9: convertida em leitura';

  -- 10. Agendamento diário expira só quem aguarda resposta e venceu.
  q := pg_temp.proposta('qa-ciclo-2', v_hoje + 5);
  update store.quotes set status = 'enviado' where id = q;
  update store.quotes set valid_until = v_hoje - 1 where id = q;
  assert store.expire_overdue_quotes() >= 1, '10: expirou ao menos uma';
  assert (select status from store.quotes where id = q) = 'expirado', '10: expirada pelo agendamento';
  assert store.expire_overdue_quotes() = 0 or
         (select count(*) from store.quote_history where quote_id = q and action = 'expirado') = 1,
    '10: sem expirar duas vezes';

  -- 11. Envio continua barrado se vencida (trava de 20261127020000).
  q := pg_temp.proposta('qa-ciclo-3', v_hoje - 1);
  begin
    update store.quotes set status = 'enviado' where id = q;
    raise exception '11: deveria recusar envio vencido';
  exception when sqlstate '22023' then null;
  end;
end $$;

\o
select 'ok 32_ciclo_da_proposta';
rollback;
