-- Proposta inválida não é enviada, aprovada nem convertida (migração 20261127020000).
-- Cria os próprios dados; transação desfeita no fim.
begin;
\o /dev/null

create function pg_temp.recusa(p_quote uuid, p_status text, p_trecho text) returns void language plpgsql as $f$
begin
  begin
    update store.quotes set status = p_status where id = p_quote;
  exception when sqlstate '22023' then
    if position(p_trecho in sqlerrm) = 0 then
      raise exception 'mensagem inesperada para %: %', p_status, sqlerrm;
    end if;
    return;
  end;
  raise exception 'deveria recusar % (%)', p_status, p_trecho;
end $f$;

create function pg_temp.orcamento(p_status text, p_total numeric, p_validade date) returns uuid language plpgsql as $f$
declare v_id uuid;
begin
  insert into store.quotes (status, title, subtotal, total, valid_until, contact_name, contact_email, source)
  values (p_status, 'QA proposta', p_total, p_total, p_validade, 'QA', 'qa.proposta@homolog.local', 'admin')
  returning id into v_id;
  return v_id;
end $f$;

do $$
declare
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  q uuid;
begin
  -- 1. Rascunho vazio e zerado não é enviado: pede o valor (mesma ordem de antes).
  q := pg_temp.orcamento('rascunho', 0, v_hoje + 10);
  perform pg_temp.recusa(q, 'enviado', 'Defina o valor');

  -- 2. Com valor mas sem item: pede o item.
  update store.quotes set total = 50, subtotal = 50 where id = q;
  perform pg_temp.recusa(q, 'enviado', 'Inclua ao menos um item');

  -- 3. Item de quantidade zero: recusa.
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price, position)
  values (q, 'Adesivo QA', 0, 0.5, 0, 0);
  perform pg_temp.recusa(q, 'enviado', 'quantidade ou valor invalido');
  update store.quote_items set quantity = 100, total_price = 50 where quote_id = q;

  -- 4. Validade vencida: pede para atualizar.
  update store.quotes set valid_until = v_hoje - 1 where id = q;
  perform pg_temp.recusa(q, 'enviado', 'Proposta vencida');

  -- 5. Completa e na validade (vale no próprio dia): envia e aprova.
  update store.quotes set valid_until = v_hoje where id = q;
  update store.quotes set status = 'enviado' where id = q;
  update store.quotes set status = 'aprovado' where id = q;
  assert (select status from store.quotes where id = q) = 'aprovado', '5: aprovado';

  -- 6. Aprovação de proposta que venceu depois do envio é recusada.
  q := pg_temp.orcamento('rascunho', 50, v_hoje + 5);
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price, position)
  values (q, 'Adesivo QA', 100, 0.5, 50, 0);
  update store.quotes set status = 'enviado' where id = q;
  update store.quotes set valid_until = v_hoje - 1 where id = q;
  perform pg_temp.recusa(q, 'aprovado', 'Proposta vencida');

  -- 7. Legado aprovado e inválido pode voltar para negociação (revisão individual).
  q := pg_temp.orcamento('rascunho', 50, v_hoje + 5);
  insert into store.quote_items (quote_id, description, quantity, unit_price, total_price, position)
  values (q, 'Adesivo QA', 100, 0.5, 50, 0);
  update store.quotes set status = 'enviado' where id = q;
  update store.quotes set status = 'aprovado' where id = q;
  delete from store.quote_items where quote_id = q;
  update store.quotes set total = 0, subtotal = 0 where id = q;
  update store.quotes set status = 'em_negociacao' where id = q;
  assert (select status from store.quotes where id = q) = 'em_negociacao', '7: reaberto';

  -- 8. Demonstração não é bloqueada.
  q := pg_temp.orcamento('rascunho', 0, v_hoje - 30);
  update store.quotes set is_demo = true where id = q;
  update store.quotes set status = 'enviado' where id = q;
  assert (select status from store.quotes where id = q) = 'enviado', '8: demo';
end $$;

\o
select 'ok 31_proposta_valida_para_envio';
rollback;
