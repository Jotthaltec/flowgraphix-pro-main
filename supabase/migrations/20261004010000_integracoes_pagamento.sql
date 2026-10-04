-- Integrações reais: eventos externos, saúde e baixa de pagamento por webhook (04/10/2026).
--
--   * store.integration_events: todo evento recebido (webhook) ou falha de
--     chamada externa, com chave única por provedor — webhook repetido não
--     duplica efeito; reprocessar é seguro.
--   * store.integration_health: estado real de cada integração (último sucesso,
--     última falha, falhas seguidas). A tela não confia em booleano de settings.
--   * store.register_gateway_charge: guarda a cobrança criada no provedor
--     (link do checkout) na cobrança pendente do pedido.
--   * store.apply_gateway_payment: aplica o pagamento confirmado pelo provedor —
--     mesma transação e mesmas regras da confirmação manual (_apply_order_payment).
--
-- Regras de negócio (documentadas em docs/integracoes.md):
--   * só "approved" confirma o pedido, e só com valor igual ao total (±0,01) em BRL;
--     divergência ou pedido cancelado viram falha para revisão manual (nada muda);
--   * estorno/chargeback de pedido pago só registra a cobrança como estornada:
--     o pedido não volta sozinho — a equipe decide.
--
-- Rollback: supabase/rollback/20261004010000_integracoes_pagamento.down.sql

-- -----------------------------------------------------------------------------
-- Núcleo da confirmação de pagamento (sem checagem de permissão)
-- -----------------------------------------------------------------------------

create or replace function store._apply_order_payment(p_order_id uuid, p_note text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order store.orders%rowtype;
  v_status text;
  v_note text := coalesce(nullif(pg_catalog.btrim(coalesce(p_note, '')), ''), 'Pagamento confirmado.');
begin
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

  perform pg_catalog.set_config('app.status_note', v_note, true);
  update store.orders set payment_status = 'pago', status = v_status where id = p_order_id;
  perform pg_catalog.set_config('app.status_note', '', true);

  update store.payments
     set status = 'pago', paid_at = coalesce(paid_at, pg_catalog.now()), note = coalesce(note, v_note)
   where order_id = p_order_id and status in ('pendente', 'processando');

  perform store.log_operation(
    'pagamento_confirmado', 'orders', p_order_id, v_note,
    jsonb_build_object('from_status', v_order.status, 'to_status', v_status,
                       'from_payment_status', v_order.payment_status)
  );

  return jsonb_build_object('already', false, 'status', v_status, 'payment_status', 'pago');
end;
$$;

revoke all on function store._apply_order_payment(uuid, text) from public, anon, authenticated;

-- A confirmação manual (site e CRM) passa a ser checagem de permissão + núcleo.
create or replace function store.confirm_order_payment(p_order_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not store.is_staff() then
    raise exception 'Sem permissão para confirmar pagamentos.' using errcode = '42501';
  end if;
  if p_note is not null and pg_catalog.length(pg_catalog.btrim(p_note)) > 500 then
    raise exception 'Observação muito longa.' using errcode = '22023';
  end if;
  return store._apply_order_payment(p_order_id, p_note);
end;
$$;

revoke all on function store.confirm_order_payment(uuid, text) from public, anon;
grant execute on function store.confirm_order_payment(uuid, text) to authenticated;

-- -----------------------------------------------------------------------------
-- Eventos e saúde
-- -----------------------------------------------------------------------------

create table if not exists store.integration_events (
  id uuid primary key default gen_random_uuid(),
  provider text not null,
  event_key text not null,
  event_type text not null,
  external_id text,
  order_id uuid references store.orders(id) on delete set null,
  status text not null default 'recebido'
    check (status in ('recebido', 'processado', 'ignorado', 'falhou')),
  attempts integer not null default 0,
  last_error text,
  payload jsonb not null default '{}'::jsonb,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  unique (provider, event_key)
);

create index if not exists integration_events_status_idx
  on store.integration_events (provider, status, received_at desc);
create index if not exists integration_events_order_idx on store.integration_events (order_id);

create table if not exists store.integration_health (
  provider text primary key,
  last_success_at timestamptz,
  last_failure_at timestamptz,
  last_error text,
  consecutive_failures integer not null default 0,
  updated_at timestamptz not null default now()
);

alter table store.integration_events enable row level security;
alter table store.integration_health enable row level security;

-- Equipe lê; ninguém grava pelo cliente: só as funções abaixo (service_role).
drop policy if exists "integracoes_eventos_equipe" on store.integration_events;
create policy "integracoes_eventos_equipe" on store.integration_events
  for select to authenticated using (store.is_staff());
drop policy if exists "integracoes_saude_equipe" on store.integration_health;
create policy "integracoes_saude_equipe" on store.integration_health
  for select to authenticated using (store.is_staff());

grant select on store.integration_events, store.integration_health to authenticated;
grant all on store.integration_events, store.integration_health to service_role;

create or replace function store.record_integration_health(p_provider text, p_ok boolean, p_error text default null)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into store.integration_health as h
    (provider, last_success_at, last_failure_at, last_error, consecutive_failures, updated_at)
  values (
    p_provider,
    case when p_ok then pg_catalog.now() end,
    case when p_ok then null else pg_catalog.now() end,
    case when p_ok then null else pg_catalog.left(p_error, 300) end,
    case when p_ok then 0 else 1 end,
    pg_catalog.now()
  )
  on conflict (provider) do update set
    last_success_at = case when p_ok then pg_catalog.now() else h.last_success_at end,
    last_failure_at = case when p_ok then h.last_failure_at else pg_catalog.now() end,
    last_error = case when p_ok then h.last_error else pg_catalog.left(p_error, 300) end,
    consecutive_failures = case when p_ok then 0 else h.consecutive_failures + 1 end,
    updated_at = pg_catalog.now();
$$;

-- Registra o evento uma vez só. Repetido devolve o existente (duplicate = true).
create or replace function store.record_integration_event(
  p_provider text,
  p_event_key text,
  p_event_type text,
  p_external_id text,
  p_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event store.integration_events%rowtype;
begin
  if coalesce(pg_catalog.btrim(p_provider), '') = '' or coalesce(pg_catalog.btrim(p_event_key), '') = '' then
    raise exception 'Evento sem provedor ou chave.' using errcode = '22023';
  end if;

  insert into store.integration_events (provider, event_key, event_type, external_id, payload)
  values (p_provider, p_event_key, p_event_type, p_external_id, coalesce(p_payload, '{}'::jsonb))
  on conflict (provider, event_key) do nothing
  returning * into v_event;

  if v_event.id is not null then
    return jsonb_build_object('id', v_event.id, 'duplicate', false, 'status', v_event.status);
  end if;

  select * into v_event from store.integration_events
   where provider = p_provider and event_key = p_event_key;
  return jsonb_build_object('id', v_event.id, 'duplicate', true, 'status', v_event.status);
end;
$$;

create or replace function store.finish_integration_event(
  p_event_id uuid,
  p_status text,
  p_order_id uuid default null,
  p_error text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_provider text;
begin
  if p_status not in ('processado', 'ignorado', 'falhou') then
    raise exception 'Situação de evento inválida.' using errcode = '22023';
  end if;
  update store.integration_events
     set status = p_status,
         attempts = attempts + 1,
         order_id = coalesce(p_order_id, order_id),
         last_error = case when p_status = 'falhou' then pg_catalog.left(p_error, 300) else null end,
         processed_at = pg_catalog.now()
   where id = p_event_id
  returning provider into v_provider;
  if v_provider is null then
    raise exception 'Evento não encontrado.' using errcode = 'P0002';
  end if;
  perform store.record_integration_health(v_provider, p_status <> 'falhou', p_error);
end;
$$;

-- -----------------------------------------------------------------------------
-- Cobrança no provedor
-- -----------------------------------------------------------------------------

-- Guarda o checkout criado no provedor. Quem chama: o dono do pedido ou a
-- equipe (a chamada ao provedor acontece antes, no servidor do site).
create or replace function store.register_gateway_charge(
  p_order_id uuid,
  p_provider text,
  p_charge_id text,
  p_payment_link text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order store.orders%rowtype;
  v_payment_id uuid;
begin
  select * into v_order from store.orders where id = p_order_id for update;
  if not found then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
  -- coalesce: auth.uid()/auth.role() nulos ou pedido sem dono dariam NULL, e
  -- NOT NULL não recusaria ninguém.
  if not coalesce(
       store.is_staff()
       or v_order.profile_id = (select auth.uid())
       or (select auth.role()) = 'service_role',
       false) then
    raise exception 'Sem permissão para pagar este pedido.' using errcode = '42501';
  end if;
  if v_order.status = 'cancelado' then
    raise exception 'Pedido cancelado.' using errcode = '22023';
  end if;
  if v_order.payment_status = 'pago' then
    raise exception 'Este pedido já está pago.' using errcode = '22023';
  end if;
  if coalesce(p_payment_link, '') !~* '^https://\S+$' or pg_catalog.length(p_payment_link) > 1000 then
    raise exception 'Link de pagamento inválido.' using errcode = '22023';
  end if;

  select id into v_payment_id from store.payments
   where order_id = p_order_id and status in ('pendente', 'processando')
   order by created_at desc limit 1 for update;

  if v_payment_id is null then
    insert into store.payments (order_id, method, status, amount, gateway, payment_link, raw)
    values (p_order_id, coalesce(v_order.payment_method, 'link_pagamento'), 'pendente', v_order.total,
            p_provider, p_payment_link, jsonb_build_object('charge_id', p_charge_id))
    returning id into v_payment_id;
  else
    update store.payments
       set gateway = p_provider, payment_link = p_payment_link,
           raw = coalesce(raw, '{}'::jsonb) || jsonb_build_object('charge_id', p_charge_id)
     where id = v_payment_id;
  end if;

  return jsonb_build_object('payment_id', v_payment_id, 'payment_link', p_payment_link);
end;
$$;

revoke all on function store.register_gateway_charge(uuid, text, text, text) from public, anon;
grant execute on function store.register_gateway_charge(uuid, text, text, text) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- Pagamento confirmado pelo provedor (webhook)
-- -----------------------------------------------------------------------------

create or replace function store.apply_gateway_payment(
  p_provider text,
  p_order_id uuid,
  p_gateway_payment_id text,
  p_status text,
  p_amount numeric,
  p_currency text default 'BRL'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order store.orders%rowtype;
  v_payment_id uuid;
  v_local text := case p_status
    when 'approved' then 'pago'
    when 'authorized' then 'processando'
    when 'pending' then 'pendente'
    when 'in_process' then 'processando'
    when 'in_mediation' then 'processando'
    when 'rejected' then 'recusado'
    when 'cancelled' then 'cancelado'
    when 'refunded' then 'estornado'
    when 'charged_back' then 'estornado'
  end;
  v_result jsonb;
begin
  if v_local is null then
    raise exception 'Situação de pagamento desconhecida.' using errcode = '22023';
  end if;
  if coalesce(pg_catalog.btrim(p_gateway_payment_id), '') = '' then
    raise exception 'Pagamento sem identificador.' using errcode = '22023';
  end if;

  select * into v_order from store.orders where id = p_order_id for update;
  if not found then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;

  if v_local = 'pago' then
    if coalesce(p_currency, '') <> 'BRL' or p_amount is null or abs(p_amount - v_order.total) > 0.01 then
      raise exception 'Valor pago diverge do total do pedido.' using errcode = '22023';
    end if;
    if v_order.status = 'cancelado' then
      raise exception 'Pagamento aprovado para pedido cancelado: devolver ao cliente.' using errcode = '22023';
    end if;
  end if;

  -- A cobrança do provedor: a já vinculada a este pagamento, senão a pendente.
  select id into v_payment_id from store.payments
   where order_id = p_order_id and gateway = p_provider and gateway_payment_id = p_gateway_payment_id
   for update;
  if v_payment_id is null then
    select id into v_payment_id from store.payments
     where order_id = p_order_id and status in ('pendente', 'processando')
     order by created_at desc limit 1 for update;
  end if;

  -- "pago" entra como pendente para o núcleo (_apply_order_payment) dar a baixa
  -- junto com o pedido; se o pedido já estava pago (confirmação manual antes do
  -- webhook), a cobrança do provedor já entra paga.
  if v_payment_id is null then
    insert into store.payments (order_id, method, status, amount, gateway, gateway_payment_id, paid_at)
    values (p_order_id, coalesce(v_order.payment_method, 'link_pagamento'),
            case when v_local <> 'pago' then v_local
                 when v_order.payment_status = 'pago' then 'pago' else 'pendente' end,
            coalesce(p_amount, v_order.total), p_provider, p_gateway_payment_id,
            case when v_local = 'pago' and v_order.payment_status = 'pago' then pg_catalog.now() end)
    returning id into v_payment_id;
  else
    update store.payments
       set gateway = p_provider, gateway_payment_id = p_gateway_payment_id,
           status = case
             when status = 'pago' and v_local <> 'estornado' then status  -- não regride pagamento
             when v_local = 'pago' and v_order.payment_status = 'pago' then 'pago'
             when v_local = 'pago' then 'pendente'                          -- o núcleo marca pago
             else v_local
           end,
           paid_at = case when v_local = 'pago' and v_order.payment_status = 'pago'
                          then coalesce(paid_at, pg_catalog.now()) else paid_at end
     where id = v_payment_id;
  end if;

  if v_local = 'pago' then
    v_result := store._apply_order_payment(
      p_order_id,
      'Pagamento aprovado no ' || p_provider || ' (' || p_gateway_payment_id || ').'
    );
    return v_result || jsonb_build_object('payment_id', v_payment_id, 'local_status', v_local);
  end if;

  perform store.log_operation(
    'pagamento_gateway', 'orders', p_order_id,
    'Pagamento ' || p_gateway_payment_id || ' no ' || p_provider || ': ' || p_status,
    jsonb_build_object('provider', p_provider, 'status', p_status, 'local_status', v_local)
  );

  return jsonb_build_object(
    'already', false,
    'payment_id', v_payment_id,
    'local_status', v_local,
    -- Estorno de pedido já pago: a equipe decide o que fazer com o pedido.
    'needs_review', v_local = 'estornado' and v_order.payment_status = 'pago'
  );
end;
$$;

revoke all on function store.record_integration_health(text, boolean, text) from public, anon, authenticated;
revoke all on function store.record_integration_event(text, text, text, text, jsonb) from public, anon, authenticated;
revoke all on function store.finish_integration_event(uuid, text, uuid, text) from public, anon, authenticated;
revoke all on function store.apply_gateway_payment(text, uuid, text, text, numeric, text) from public, anon, authenticated;
grant execute on function store.record_integration_health(text, boolean, text) to service_role;
grant execute on function store.record_integration_event(text, text, text, text, jsonb) to service_role;
grant execute on function store.finish_integration_event(uuid, text, uuid, text) to service_role;
grant execute on function store.apply_gateway_payment(text, uuid, text, text, numeric, text) to service_role;
