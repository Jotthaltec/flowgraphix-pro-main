-- Desfaz 20261003020000_operacoes_transacionais.sql.
-- Remove as funções novas e o gatilho da matriz de orçamento, e devolve
-- store.crm_set_order_payment à versão de 20261002020000. Nenhum dado é apagado:
-- o histórico gravado (activity_logs, quote_history, order_status_history) fica.
begin;

drop trigger if exists tr_guard_quote_status on store.quotes;
drop function if exists store.guard_quote_status();
drop function if exists store.change_quote_status(uuid, text, text);
drop function if exists store.quote_transition_allowed(text, text);
drop function if exists store.set_order_shipment(uuid, text, text, text);

create or replace function store.crm_set_order_payment(p_order_id uuid, p_crm_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text := case p_crm_status
    when 'pago' then 'pago'
    when 'entrada_paga' then 'processando'
    when 'nao_pago' then 'pendente'
  end;
begin
  if not store.is_staff() then
    raise exception 'Sem permissao para alterar pagamentos.' using errcode = '42501';
  end if;
  if v_status is null then
    raise exception 'Status de pagamento invalido: %', p_crm_status using errcode = '22023';
  end if;

  update store.orders set
    payment_status = v_status,
    status = case
      when v_status = 'pago' and status in ('pedido_recebido', 'aguardando_pagamento', 'pagamento_analise')
        then 'pago'
      else status
    end
  where id = p_order_id;
  if not found then
    raise exception 'Pedido nao encontrado na loja.' using errcode = 'P0002';
  end if;

  if v_status = 'pago' then
    update store.payments set status = 'pago', paid_at = pg_catalog.now(),
      note = coalesce(note, 'Confirmado pelo Financeiro do Flow.')
    where order_id = p_order_id and status = 'pendente';
  end if;
end;
$$;

revoke all on function store.crm_set_order_payment(uuid, text) from public, anon;
grant execute on function store.crm_set_order_payment(uuid, text) to authenticated;

drop function if exists store.confirm_order_payment(uuid, text);
drop function if exists store.log_operation(text, text, uuid, text, jsonb);

commit;
