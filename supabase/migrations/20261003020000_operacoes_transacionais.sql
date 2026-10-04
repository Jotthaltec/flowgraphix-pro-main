-- Operações transacionais compartilhadas pela loja e pelo CRM (03/10/2026).
--
-- Antes, três jornadas gravavam em etapas independentes a partir do frontend:
--   * confirmar pagamento (loja): pedido, cobrança e financeiro em três UPDATEs;
--     a situação virava "pago" mesmo com o pedido em produção ou cancelado;
--   * rastreio (loja e CRM): store.orders.tracking_code e depois store.shipments;
--     o CRM ainda apagava a transportadora a cada gravação;
--   * situação do orçamento: UPDATE direto na tabela, sem regra de transição —
--     o CRM aprovava/recusava até orçamento já convertido em pedido.
--
-- Agora cada jornada é uma função: uma transação, com a linha travada (FOR
-- UPDATE serializa chamadas concorrentes), permissão checada no banco, regra de
-- transição validada, histórico gravado e repetição sem efeito (idempotente).
-- Os erros têm código e mensagem curtos, sem detalhes internos:
--   42501 sem permissão · P0002 não encontrado · 22023 operação inválida.
--
-- Regras aprovadas pelo usuário em 03/10/2026:
--   * pagamento: a regra do Financeiro do CRM — a situação só avança para "pago"
--     a partir de pedido_recebido, aguardando_pagamento ou pagamento_analise;
--     pedido já adiante mantém a situação; pedido cancelado recusa;
--   * orçamento: matriz de store.quote_transition_allowed abaixo; o cliente só
--     responde (aprovar, recusar, negociar) proposta enviada e dentro da validade.
--
-- Rollback: supabase/rollback/20261003020000_operacoes_transacionais.down.sql

-- -----------------------------------------------------------------------------
-- Auditoria comum
-- -----------------------------------------------------------------------------

create or replace function store.log_operation(
  p_action text,
  p_entity text,
  p_entity_id uuid,
  p_description text,
  p_metadata jsonb default '{}'::jsonb
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into store.activity_logs (actor_id, actor_name, action, entity, entity_id, description, metadata)
  select (select auth.uid()),
         (select p.full_name from store.profiles p where p.id = (select auth.uid())),
         p_action, p_entity, p_entity_id::text, p_description, coalesce(p_metadata, '{}'::jsonb);
$$;

revoke all on function store.log_operation(text, text, uuid, text, jsonb) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 1. Confirmação de pagamento
-- -----------------------------------------------------------------------------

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

-- O Financeiro do CRM passa pelo mesmo caminho ao marcar "pago".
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
    raise exception 'Sem permissão para alterar pagamentos.' using errcode = '42501';
  end if;
  if v_status is null then
    raise exception 'Situação de pagamento inválida.' using errcode = '22023';
  end if;

  if v_status = 'pago' then
    perform store.confirm_order_payment(p_order_id, 'Confirmado pelo Financeiro do Flow.');
    return;
  end if;

  update store.orders set payment_status = v_status where id = p_order_id;
  if not found then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
end;
$$;

revoke all on function store.crm_set_order_payment(uuid, text) from public, anon;
grant execute on function store.crm_set_order_payment(uuid, text) to authenticated;

-- -----------------------------------------------------------------------------
-- 2. Envio e rastreio
--
-- p_tracking_code: sempre gravado (vazio limpa).
-- p_carrier e p_tracking_url: null mantém o que já existe, vazio limpa.
-- -----------------------------------------------------------------------------

create or replace function store.set_order_shipment(
  p_order_id uuid,
  p_tracking_code text,
  p_carrier text default null,
  p_tracking_url text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order store.orders%rowtype;
  v_shipment store.shipments%rowtype;
  v_code text := nullif(pg_catalog.btrim(coalesce(p_tracking_code, '')), '');
  v_carrier text;
  v_url text;
begin
  if not store.is_staff() then
    raise exception 'Sem permissão para alterar o envio.' using errcode = '42501';
  end if;
  if pg_catalog.length(coalesce(v_code, '')) > 100 or pg_catalog.length(coalesce(p_carrier, '')) > 100 then
    raise exception 'Código de rastreio ou transportadora muito longo.' using errcode = '22023';
  end if;
  if p_tracking_url is not null and pg_catalog.btrim(p_tracking_url) <> ''
     and (pg_catalog.length(p_tracking_url) > 500 or pg_catalog.btrim(p_tracking_url) !~* '^https?://\S+$') then
    raise exception 'Endereço de rastreio inválido.' using errcode = '22023';
  end if;

  select * into v_order from store.orders where id = p_order_id for update;
  if not found then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;

  select * into v_shipment from store.shipments
   where order_id = p_order_id order by created_at, id limit 1 for update;

  v_carrier := case when p_carrier is null then v_shipment.carrier
                    else nullif(pg_catalog.btrim(p_carrier), '') end;
  v_url := case when p_tracking_url is null then v_shipment.tracking_url
                else nullif(pg_catalog.btrim(p_tracking_url), '') end;

  if v_shipment.id is not null
     and v_order.tracking_code is not distinct from v_code
     and v_shipment.tracking_code is not distinct from v_code
     and v_shipment.carrier is not distinct from v_carrier
     and v_shipment.tracking_url is not distinct from v_url then
    return jsonb_build_object('changed', false, 'shipment_id', v_shipment.id);
  end if;

  update store.orders set tracking_code = v_code where id = p_order_id;

  if v_shipment.id is null then
    insert into store.shipments (order_id, method, carrier, tracking_code, tracking_url, cost)
    values (p_order_id, coalesce(v_order.shipping_method, 'retirada'), v_carrier, v_code, v_url,
            coalesce(v_order.shipping_cost, 0))
    returning * into v_shipment;
  else
    update store.shipments
       set carrier = v_carrier, tracking_code = v_code, tracking_url = v_url
     where id = v_shipment.id
    returning * into v_shipment;
  end if;

  perform store.log_operation(
    'envio_atualizado', 'orders', p_order_id, coalesce(v_code, 'Sem código'),
    jsonb_build_object('carrier', v_carrier, 'tracking_code', v_code, 'shipment_id', v_shipment.id)
  );

  return jsonb_build_object('changed', true, 'shipment_id', v_shipment.id);
end;
$$;

revoke all on function store.set_order_shipment(uuid, text, text, text) from public, anon;
grant execute on function store.set_order_shipment(uuid, text, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- 3. Situação do orçamento
-- -----------------------------------------------------------------------------

create or replace function store.quote_transition_allowed(p_from text, p_to text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (p_from, p_to) in (
    ('rascunho', 'enviado'),
    ('enviado', 'visualizado'), ('enviado', 'em_negociacao'), ('enviado', 'aprovado'),
    ('enviado', 'recusado'), ('enviado', 'expirado'),
    ('visualizado', 'em_negociacao'), ('visualizado', 'aprovado'),
    ('visualizado', 'recusado'), ('visualizado', 'expirado'),
    ('em_negociacao', 'enviado'), ('em_negociacao', 'aprovado'),
    ('em_negociacao', 'recusado'), ('em_negociacao', 'expirado'),
    ('recusado', 'enviado'),
    ('expirado', 'enviado'),
    ('aprovado', 'em_negociacao'),
    ('aprovado', 'convertido')
  );
$$;

grant execute on function store.quote_transition_allowed(text, text) to authenticated, service_role;

-- Vale para qualquer caminho, inclusive UPDATE direto: a matriz é do banco.
create or replace function store.guard_quote_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status is not distinct from old.status then
    return new;
  end if;
  if not store.quote_transition_allowed(old.status, new.status) then
    raise exception 'Mudança de situação não permitida: % → %.', old.status, new.status
      using errcode = '22023';
  end if;
  if new.status = 'convertido' and new.converted_order_id is null then
    raise exception 'Orçamento só vira "convertido" pela conversão em pedido.' using errcode = '22023';
  end if;
  return new;
end;
$$;

drop trigger if exists tr_guard_quote_status on store.quotes;
create trigger tr_guard_quote_status
  before update of status on store.quotes
  for each row execute function store.guard_quote_status();

create or replace function store.change_quote_status(
  p_quote_id uuid,
  p_status text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quote store.quotes%rowtype;
  v_uid uuid := (select auth.uid());
  v_note text := nullif(pg_catalog.btrim(coalesce(p_note, '')), '');
  v_manager boolean;
  v_customer boolean;
  v_label text;
begin
  if v_uid is null then
    raise exception 'Sessão expirada.' using errcode = '42501';
  end if;
  if p_status = 'convertido' then
    raise exception 'Para gerar o pedido, use a conversão do orçamento.' using errcode = '22023';
  end if;
  if v_note is not null and pg_catalog.length(v_note) > 2000 then
    raise exception 'Mensagem muito longa.' using errcode = '22023';
  end if;

  select * into v_quote from store.quotes where id = p_quote_id for update;
  if not found then
    raise exception 'Orçamento não encontrado.' using errcode = 'P0002';
  end if;

  -- coalesce: com coluna nula, "in"/"=" dão NULL, e NOT NULL não recusaria ninguém.
  v_manager := store.is_staff()
    or coalesce(v_uid = any (array[v_quote.created_by, v_quote.reseller_id, v_quote.seller_id]), false);
  v_customer := coalesce(v_uid = v_quote.profile_id, false);
  if not v_manager and not v_customer then
    raise exception 'Sem permissão para alterar este orçamento.' using errcode = '42501';
  end if;

  if v_quote.status = p_status then
    return jsonb_build_object('changed', false, 'status', p_status,
                              'number', v_quote.number, 'public_token', v_quote.public_token);
  end if;

  if not store.quote_transition_allowed(v_quote.status, p_status) then
    raise exception 'Mudança de situação não permitida.' using errcode = '22023';
  end if;

  if not v_manager then
    if v_quote.status not in ('enviado', 'visualizado', 'em_negociacao')
       or p_status not in ('aprovado', 'recusado', 'em_negociacao') then
      raise exception 'Sem permissão para alterar este orçamento.' using errcode = '42501';
    end if;
    if v_quote.valid_until is not null and v_quote.valid_until < current_date then
      raise exception 'Proposta expirada.' using errcode = '22023';
    end if;
  end if;

  update store.quotes
     set status = p_status,
         responded_at = case when p_status in ('aprovado', 'recusado', 'em_negociacao')
                              then pg_catalog.now() else responded_at end
   where id = p_quote_id;

  select p.full_name into v_label from store.profiles p where p.id = v_uid;
  insert into store.quote_history (quote_id, action, note, actor_id, actor_label)
  values (p_quote_id, p_status, v_note, v_uid, v_label);

  -- Resposta do cliente avisa quem montou o orçamento (como a proposta pública).
  if not v_manager and v_quote.created_by is not null then
    insert into store.notifications (profile_id, event, title, body, link)
    values (
      v_quote.created_by,
      case when p_status = 'aprovado' then 'orcamento_aprovado' else 'orcamento_enviado' end,
      'Orçamento ' || v_quote.number || ': ' || case p_status
        when 'aprovado' then 'aprovado' when 'recusado' then 'recusado' else 'em negociação' end,
      coalesce(v_note, 'O cliente respondeu ao orçamento.'),
      '/admin/orcamentos/' || p_quote_id
    );
  end if;

  return jsonb_build_object('changed', true, 'status', p_status, 'from', v_quote.status,
                            'number', v_quote.number, 'public_token', v_quote.public_token);
end;
$$;

revoke all on function store.change_quote_status(uuid, text, text) from public, anon;
grant execute on function store.change_quote_status(uuid, text, text) to authenticated;
