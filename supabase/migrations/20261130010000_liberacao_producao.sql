-- Fase 4 · liberação para produção (decisões do dono em 29/11/2026)
--
-- 1. Entrada por pedido: 0%, 50% ou 100% do total precisa estar pago para a
--    produção começar. Fica na proposta (deposit_pct) e passa para o pedido.
--    Padrão: compra do cliente (loja, painel, revenda, marketplace) 100%;
--    proposta e venda da equipe (vendedor, WhatsApp, balcão) 50%.
--    0% só com admin ou vendedor autorizado (seller_profiles.can_waive_deposit).
--    Faturado (revenda com prazo aprovado) conta como entrada paga.
-- 2. Arte resolvida: cada item com prova aprovada ou "arte dispensada" pela
--    equipe (motivo obrigatório).
-- 3. A aprovação pode ser do cliente ou registrada pela equipe em nome dele,
--    com nota de como o cliente aprovou e o nome de quem registrou.
-- 4. Arte resolvida + entrada paga => pedido vai sozinho para
--    "aprovado_producao" e a OP nasce. Sem isso, o banco recusa entrar em
--    produção, venha o pedido da loja, do CRM ou de uma OP criada à mão.
-- 5. Saída (enviado/entregue/concluído) continua exigindo 100% (20261129020000).
-- 6. Pagamento parcial: register_order_payment registra a entrada sem marcar o
--    pedido como pago; "Entrada paga" do Financeiro do CRM passa a registrar 50%.

/* ------------------------------- Colunas ------------------------------- */

alter table store.quotes
  add column if not exists deposit_pct smallint not null default 50;
alter table store.quotes drop constraint if exists quotes_deposit_pct_check;
alter table store.quotes
  add constraint quotes_deposit_pct_check check (deposit_pct in (0, 50, 100));

-- Pedidos existentes ficam com 100% (regra anterior: produção depois de pago).
alter table store.orders
  add column if not exists deposit_pct smallint not null default 100;
alter table store.orders drop constraint if exists orders_deposit_pct_check;
alter table store.orders
  add constraint orders_deposit_pct_check check (deposit_pct in (0, 50, 100));
-- Sem default: o gatilho abaixo escolhe pela origem (NOT NULL é conferido
-- depois dos gatilhos BEFORE).
alter table store.orders alter column deposit_pct drop default;

alter table store.seller_profiles
  add column if not exists can_waive_deposit boolean not null default false;

alter table store.order_items
  add column if not exists art_waived_reason text,
  add column if not exists art_waived_by uuid references auth.users(id) on delete set null,
  add column if not exists art_waived_at timestamptz;
alter table store.order_items drop constraint if exists order_items_art_status_check;
alter table store.order_items
  add constraint order_items_art_status_check check (art_status in (
    'pendente', 'em_analise', 'aguardando_aprovacao', 'aprovada', 'reprovada',
    'alteracao_solicitada', 'dispensada'));

alter table store.art_approvals
  add column if not exists on_behalf boolean not null default false;

/* ------------------------------ Consultas ------------------------------ */

create or replace function store.can_waive_deposit()
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select store.is_admin()
      or exists (select 1 from store.seller_profiles sp
                  where sp.profile_id = auth.uid() and sp.can_waive_deposit);
$$;

-- Quanto do total já entrou (crédito interno fica fora: o total já o desconta).
create or replace function store.order_amount_paid(p_order_id uuid)
returns numeric
language sql
stable
security definer
set search_path to ''
as $$
  select case when o.payment_status = 'pago' then o.total
              else least(o.total, coalesce((
                select sum(p.amount) from store.payments p
                 where p.order_id = o.id and p.status = 'pago'
                   and p.method is distinct from 'credito_interno'), 0))
         end
    from store.orders o where o.id = p_order_id;
$$;

create or replace function store._deposit_released(
  p_order_id uuid, p_total numeric, p_payment_status text, p_payment_method text, p_deposit_pct smallint
) returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select p_payment_status = 'pago'
      or p_payment_method = 'faturado'
      or coalesce(p_deposit_pct, 100) = 0
      or coalesce(p_total, 0) <= 0
      or coalesce((select sum(p.amount) from store.payments p
                    where p.order_id = p_order_id and p.status = 'pago'
                      and p.method is distinct from 'credito_interno'), 0)
         >= round(p_total * p_deposit_pct / 100.0, 2) - 0.01;
$$;

create or replace function store.order_art_resolved(p_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select exists (select 1 from store.order_items i where i.order_id = p_order_id)
     and not exists (select 1 from store.order_items i
                      where i.order_id = p_order_id
                        and i.art_status not in ('aprovada', 'dispensada'));
$$;

-- Situação da liberação, para as telas da loja e do CRM.
create or replace function store.order_release_status(p_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_order store.orders%rowtype;
  v_paid numeric;
  v_due numeric;
begin
  select * into v_order from store.orders where id = p_order_id;
  if v_order.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
  if not (store.is_staff() or v_order.profile_id = auth.uid() or v_order.reseller_id = auth.uid()) then
    raise exception 'Sem acesso a este pedido.' using errcode = '42501';
  end if;
  v_paid := store.order_amount_paid(p_order_id);
  v_due := round(v_order.total * v_order.deposit_pct / 100.0, 2);
  return jsonb_build_object(
    'deposit_pct', v_order.deposit_pct,
    'deposit_amount', v_due,
    'amount_paid', v_paid,
    'amount_open', greatest(0, v_order.total - v_paid),
    'payment_released', store._deposit_released(v_order.id, v_order.total, v_order.payment_status,
                                                v_order.payment_method, v_order.deposit_pct),
    'art_resolved', store.order_art_resolved(p_order_id),
    'items_pending_art', (select count(*) from store.order_items i
                           where i.order_id = p_order_id and i.art_status not in ('aprovada', 'dispensada')),
    'in_production', exists (select 1 from store.production_orders po where po.order_id = p_order_id)
  );
end;
$$;

/* ------------------------- Liberação automática ------------------------- */

create or replace function store.release_production_if_ready(p_order_id uuid)
returns boolean
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_order store.orders%rowtype;
begin
  select * into v_order from store.orders where id = p_order_id for update;
  if v_order.id is null
     or v_order.status not in ('pedido_recebido', 'aguardando_pagamento', 'pagamento_analise', 'pago',
                               'aguardando_arquivos', 'arte_analise', 'arte_criacao',
                               'aguardando_aprovacao', 'alteracao_solicitada')
     or not store.order_art_resolved(p_order_id)
     or not store._deposit_released(v_order.id, v_order.total, v_order.payment_status,
                                    v_order.payment_method, v_order.deposit_pct) then
    return false;
  end if;

  perform pg_catalog.set_config('app.status_note', 'Arte resolvida e entrada paga: liberado para produção.', true);
  update store.orders set status = 'aprovado_producao' where id = p_order_id;
  perform pg_catalog.set_config('app.status_note', '', true);
  return true;
end;
$$;

/* ------------------------------- Travas ------------------------------- */

-- Entrar em produção exige arte resolvida e entrada paga.
create or replace function store.guard_production_release()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_pending integer;
  v_paid numeric;
begin
  if new.status not in ('aprovado_producao', 'em_producao', 'acabamento', 'controle_qualidade', 'embalagem')
     or new.is_demo is true
     or (tg_op = 'UPDATE' and old.status in ('aprovado_producao', 'em_producao', 'acabamento',
                                              'controle_qualidade', 'embalagem', 'pronto_retirada',
                                              'enviado', 'entregue', 'concluido')) then
    return new;
  end if;

  select count(*) into v_pending from store.order_items i
   where i.order_id = new.id and i.art_status not in ('aprovada', 'dispensada');
  if v_pending > 0 then
    raise exception 'Produção bloqueada: % item(ns) sem arte aprovada ou dispensada.', v_pending
      using errcode = '22023';
  end if;

  if not store._deposit_released(new.id, new.total, new.payment_status, new.payment_method, new.deposit_pct) then
    v_paid := store.order_amount_paid(new.id);
    raise exception 'Produção bloqueada: falta a entrada de % (R$ %). Pago até agora: R$ %.',
      new.deposit_pct || '%',
      replace(pg_catalog.to_char(round(new.total * new.deposit_pct / 100.0, 2), 'FM999999990.00'), '.', ','),
      replace(pg_catalog.to_char(coalesce(v_paid, 0), 'FM999999990.00'), '.', ',')
      using errcode = '22023';
  end if;
  return new;
end;
$$;

drop trigger if exists tr_guard_production_release on store.orders;
create trigger tr_guard_production_release
  before insert or update of status on store.orders
  for each row execute function store.guard_production_release();

-- A mesma trava para OP criada direto (CRM, admin).
create or replace function store.guard_production_order_insert()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_order store.orders%rowtype;
begin
  if new.order_id is null or new.is_demo is true then
    return new;
  end if;
  select * into v_order from store.orders where id = new.order_id;
  if v_order.id is null or v_order.is_demo is true then
    return new;
  end if;
  if not store.order_art_resolved(v_order.id) then
    raise exception 'Produção bloqueada: o pedido % tem item sem arte aprovada ou dispensada.', v_order.number
      using errcode = '22023';
  end if;
  if not store._deposit_released(v_order.id, v_order.total, v_order.payment_status,
                                 v_order.payment_method, v_order.deposit_pct) then
    raise exception 'Produção bloqueada: o pedido % ainda não tem a entrada de % paga.', v_order.number, v_order.deposit_pct || '%'
      using errcode = '22023';
  end if;
  return new;
end;
$$;

drop trigger if exists tr_guard_production_order_insert on store.production_orders;
create trigger tr_guard_production_order_insert
  before insert on store.production_orders
  for each row execute function store.guard_production_order_insert();

-- Entrada do pedido: herda da proposta; compra do cliente 100%; venda da equipe 50%.
create or replace function store.set_order_deposit_default()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if new.deposit_pct is null then
    new.deposit_pct := coalesce(
      (select q.deposit_pct from store.quotes q where q.id = new.quote_id),
      -- Compra feita pelo próprio cliente paga no checkout; venda da equipe, 50%.
      case when coalesce(new.source, 'loja') in ('loja', 'painel', 'revendedor', 'marketplace') then 100 else 50 end
    );
  end if;
  return new;
end;
$$;

drop trigger if exists tr_set_order_deposit_default on store.orders;
create trigger tr_set_order_deposit_default
  before insert on store.orders
  for each row execute function store.set_order_deposit_default();

-- Entrada 0% na proposta só com autorização.
create or replace function store.guard_quote_deposit()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if new.deposit_pct = 0
     and (tg_op = 'INSERT' or old.deposit_pct is distinct from 0)
     and auth.uid() is not null
     and not store.can_waive_deposit() then
    raise exception 'Entrada 0%% só pode ser definida pelo admin ou por vendedor autorizado.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists tr_guard_quote_deposit on store.quotes;
create trigger tr_guard_quote_deposit
  before insert or update of deposit_pct on store.quotes
  for each row execute function store.guard_quote_deposit();

-- Aprovação registrada pela equipe: quem registrou e como o cliente aprovou.
create or replace function store.stamp_art_approval()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_uid uuid := auth.uid();
  v_owner boolean;
begin
  if v_uid is null then
    return new;
  end if;
  new.decided_by := v_uid;
  new.decided_by_name := coalesce((select p.full_name from store.profiles p where p.id = v_uid), new.decided_by_name);
  select (o.profile_id = v_uid or o.reseller_id = v_uid) into v_owner
    from store.orders o where o.id = new.order_id;
  new.on_behalf := not coalesce(v_owner, false);
  if new.on_behalf and nullif(pg_catalog.btrim(coalesce(new.comment, '')), '') is null then
    raise exception 'Informe como o cliente respondeu (ex.: "aprovou pelo WhatsApp em 29/11").'
      using errcode = '22023';
  end if;
  return new;
end;
$$;

drop trigger if exists tr_stamp_art_approval on store.art_approvals;
create trigger tr_stamp_art_approval
  before insert on store.art_approvals
  for each row execute function store.stamp_art_approval();

/* ------------------------------ Decisão de arte ------------------------------ */

create or replace function store.apply_art_decision()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  -- Decisão sem item aponta para o pedido inteiro (é como o link público age).
  -- Item com arte dispensada não muda por decisão do pedido inteiro.
  if new.order_item_id is not null then
    update store.order_items
       set art_status = new.status
     where id = new.order_item_id
       and art_status is distinct from new.status;
  else
    update store.order_items
       set art_status = new.status
     where order_id = new.order_id
       and art_status <> 'dispensada'
       and art_status is distinct from new.status;
  end if;

  if new.status in ('reprovada', 'alteracao_solicitada') then
    update store.orders
       set status = 'alteracao_solicitada'
     where id = new.order_id
       and status not in ('cancelado', 'concluido', 'entregue')
       and status is distinct from 'alteracao_solicitada';
    return new;
  end if;

  if store.order_art_resolved(new.order_id) and not store.release_production_if_ready(new.order_id) then
    -- Arte pronta, falta a entrada.
    update store.orders
       set status = 'aguardando_pagamento'
     where id = new.order_id
       and status in ('aguardando_arquivos', 'arte_analise', 'arte_criacao',
                      'aguardando_aprovacao', 'alteracao_solicitada');
  end if;
  return new;
end;
$$;

-- Equipe dispensa a prova de um item (produto sem personalização, arquivo pronto).
create or replace function store.waive_item_art(p_item_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_reason text := nullif(pg_catalog.btrim(coalesce(p_reason, '')), '');
  v_item store.order_items%rowtype;
  v_status text;
  v_released boolean;
begin
  if not store.is_staff() then
    raise exception 'Somente a equipe pode dispensar a arte.' using errcode = '42501';
  end if;
  if v_reason is null then
    raise exception 'Informe por que a prova é dispensada.' using errcode = '22023';
  end if;
  if pg_catalog.length(v_reason) > 500 then
    raise exception 'Motivo muito longo.' using errcode = '22023';
  end if;

  select * into v_item from store.order_items where id = p_item_id for update;
  if v_item.id is null then
    raise exception 'Item não encontrado.' using errcode = 'P0002';
  end if;
  select status into v_status from store.orders where id = v_item.order_id for update;
  if v_status in ('cancelado', 'enviado', 'entregue', 'concluido') then
    raise exception 'Pedido encerrado: a arte não pode mais ser alterada.' using errcode = '22023';
  end if;
  if v_item.art_status = 'dispensada' then
    return jsonb_build_object('already', true, 'released', false);
  end if;

  update store.order_items
     set art_status = 'dispensada', art_waived_reason = v_reason,
         art_waived_by = auth.uid(), art_waived_at = pg_catalog.now()
   where id = p_item_id;

  perform store.log_operation('arte_dispensada', 'orders', v_item.order_id,
    'Prova dispensada em "' || v_item.product_name || '": ' || v_reason,
    jsonb_build_object('order_item_id', p_item_id, 'from_art_status', v_item.art_status));

  v_released := store.release_production_if_ready(v_item.order_id);
  if not v_released and store.order_art_resolved(v_item.order_id) then
    update store.orders set status = 'aguardando_pagamento'
     where id = v_item.order_id
       and status in ('aguardando_arquivos', 'arte_analise', 'arte_criacao',
                      'aguardando_aprovacao', 'alteracao_solicitada');
  end if;
  return jsonb_build_object('already', false, 'released', v_released);
end;
$$;

/* ------------------------------- Entrada ------------------------------- */

create or replace function store.set_order_deposit(p_order_id uuid, p_pct integer)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_order store.orders%rowtype;
begin
  if not store.is_staff() then
    raise exception 'Somente a equipe pode alterar a entrada.' using errcode = '42501';
  end if;
  if p_pct is null or p_pct not in (0, 50, 100) then
    raise exception 'Entrada deve ser 0%%, 50%% ou 100%%.' using errcode = '22023';
  end if;
  if p_pct = 0 and not store.can_waive_deposit() then
    raise exception 'Entrada 0%% só pode ser definida pelo admin ou por vendedor autorizado.' using errcode = '42501';
  end if;

  select * into v_order from store.orders where id = p_order_id for update;
  if v_order.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from store.production_orders po where po.order_id = p_order_id)
     or v_order.status in ('cancelado', 'aprovado_producao', 'em_producao', 'acabamento',
                           'controle_qualidade', 'embalagem', 'pronto_retirada',
                           'enviado', 'entregue', 'concluido') then
    raise exception 'O pedido já foi liberado ou encerrado: a entrada não muda mais.' using errcode = '22023';
  end if;
  if v_order.deposit_pct = p_pct then
    return jsonb_build_object('changed', false, 'released', false);
  end if;

  update store.orders set deposit_pct = p_pct where id = p_order_id;
  perform store.log_operation('entrada_alterada', 'orders', p_order_id,
    'Entrada para produção: ' || v_order.deposit_pct || '% -> ' || p_pct || '%.',
    jsonb_build_object('from', v_order.deposit_pct, 'to', p_pct));

  return jsonb_build_object('changed', true, 'released', store.release_production_if_ready(p_order_id));
end;
$$;

-- Pagamento parcial (entrada) ou do restante, registrado pela equipe.
create or replace function store.register_order_payment(
  p_order_id uuid, p_amount numeric, p_method text default null, p_note text default null
) returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_order store.orders%rowtype;
  v_amount numeric(12,2) := round(p_amount, 2);
  v_note text := nullif(pg_catalog.btrim(coalesce(p_note, '')), '');
  v_paid numeric(12,2);
  v_open numeric(12,2);
  v_pending store.payments%rowtype;
  v_result jsonb;
begin
  if not store.is_staff() then
    raise exception 'Sem permissão para registrar pagamentos.' using errcode = '42501';
  end if;
  if v_note is not null and pg_catalog.length(v_note) > 500 then
    raise exception 'Observação muito longa.' using errcode = '22023';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'Informe um valor maior que zero.' using errcode = '22023';
  end if;

  select * into v_order from store.orders where id = p_order_id for update;
  if v_order.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
  if v_order.status = 'cancelado' then
    raise exception 'Pedido cancelado não recebe pagamento.' using errcode = '22023';
  end if;
  if v_order.payment_status = 'pago' then
    return jsonb_build_object('already', true, 'payment_status', 'pago');
  end if;

  v_paid := store.order_amount_paid(p_order_id);
  v_open := v_order.total - v_paid;
  if v_amount > v_open + 0.01 then
    raise exception 'Valor maior que o saldo em aberto (R$ %).', replace(pg_catalog.to_char(v_open, 'FM999999990.00'), '.', ',')
      using errcode = '22023';
  end if;

  -- Quita o saldo: mesma baixa do "confirmar pagamento".
  if v_amount >= v_open - 0.01 then
    return store._apply_order_payment(p_order_id, coalesce(v_note, 'Pagamento do saldo registrado.'))
           || jsonb_build_object('partial', false);
  end if;

  -- Parcial: a cobrança pendente diminui e a parte paga vira um lançamento pago.
  select * into v_pending from store.payments
   where order_id = p_order_id and status in ('pendente', 'processando')
     and method is distinct from 'credito_interno'
   order by created_at desc limit 1 for update;
  if v_pending.id is not null then
    update store.payments set amount = greatest(0, amount - v_amount) where id = v_pending.id;
  end if;
  insert into store.payments (order_id, method, status, amount, paid_at, note, created_by)
  values (p_order_id, coalesce(nullif(p_method, ''), v_pending.method, v_order.payment_method, 'combinado'),
          'pago', v_amount, pg_catalog.now(), coalesce(v_note, 'Entrada registrada.'), auth.uid());

  update store.orders set payment_status = 'processando'
   where id = p_order_id and payment_status = 'pendente';

  perform store.log_operation('pagamento_parcial', 'orders', p_order_id,
    'Pagamento parcial de R$ ' || replace(pg_catalog.to_char(v_amount, 'FM999999990.00'), '.', ',') || coalesce(': ' || v_note, '.'),
    jsonb_build_object('amount', v_amount, 'paid_before', v_paid));

  v_result := jsonb_build_object(
    'already', false, 'partial', true,
    'amount_paid', v_paid + v_amount,
    'released', store.release_production_if_ready(p_order_id));
  return v_result;
end;
$$;

-- "Entrada paga" no Financeiro do CRM registra 50% do total (o que faltar).
create or replace function store.crm_set_order_payment(p_order_id uuid, p_crm_status text)
returns void
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_order store.orders%rowtype;
  v_missing numeric(12,2);
begin
  if not store.is_staff() then
    raise exception 'Sem permissão para alterar pagamentos.' using errcode = '42501';
  end if;
  if p_crm_status not in ('pago', 'entrada_paga', 'nao_pago') or p_crm_status is null then
    raise exception 'Situação de pagamento inválida.' using errcode = '22023';
  end if;

  if p_crm_status = 'pago' then
    perform store.confirm_order_payment(p_order_id, 'Confirmado pelo Financeiro do Flow.');
    return;
  end if;

  select * into v_order from store.orders where id = p_order_id for update;
  if v_order.id is null then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;

  if p_crm_status = 'entrada_paga' then
    v_missing := round(v_order.total * 0.5, 2) - store.order_amount_paid(p_order_id);
    if v_missing > 0 and v_order.payment_status <> 'pago' then
      perform store.register_order_payment(p_order_id, v_missing, null, 'Entrada de 50% pelo Financeiro do Flow.');
    end if;
    update store.orders set payment_status = 'processando'
     where id = p_order_id and payment_status = 'pendente';
    return;
  end if;

  update store.orders set payment_status = 'pendente' where id = p_order_id;
end;
$$;

/* ------------------- Baixa total também libera a produção ------------------- */

create or replace function store._apply_order_payment(p_order_id uuid, p_note text)
returns jsonb
language plpgsql
security definer
set search_path to ''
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
   where order_id = p_order_id and status in ('pendente', 'processando') and amount > 0;
  update store.payments set status = 'cancelado'
   where order_id = p_order_id and status in ('pendente', 'processando') and amount = 0;

  perform store.log_operation(
    'pagamento_confirmado', 'orders', p_order_id, v_note,
    jsonb_build_object('from_status', v_order.status, 'to_status', v_status,
                       'from_payment_status', v_order.payment_status)
  );

  if store.release_production_if_ready(p_order_id) then
    v_status := 'aprovado_producao';
  end if;

  return jsonb_build_object('already', false, 'status', v_status, 'payment_status', 'pago');
end;
$$;

/* ------------- Produção imediata no lançamento dispensa a prova ------------- */

do $patch$
declare
  v_def text := replace(pg_get_functiondef('store.create_order(jsonb,jsonb,text)'::regprocedure), E'\r', '');
  v_old text := E'    if v_create_production then\n      insert into store.production_orders (';
  v_new text := E'    if v_create_production then\n'
    || E'      -- Lançado já para produzir (balcão pago): a prova fica dispensada (20261130010000).\n'
    || E'      update store.order_items\n'
    || E'         set art_status = ''dispensada'', art_waived_reason = ''Produção imediata no lançamento do pedido.'',\n'
    || E'             art_waived_by = v_actor, art_waived_at = now()\n'
    || E'       where id = v_item_id;\n'
    || E'      insert into store.production_orders (';
begin
  if position(v_old in v_def) = 0 then
    raise exception 'create_order: trecho da produção imediata não encontrado';
  end if;
  execute replace(v_def, v_old, v_new);
end
$patch$;

/* ------------------ Link público mostra a entrada exigida ------------------ */

do $patch$
declare
  v_def text := replace(pg_get_functiondef('store.get_public_quote(text)'::regprocedure), E'\r', '');
  v_old text := $q$'payment_terms', q.payment_terms,$q$;
  v_new text := $q$'payment_terms', q.payment_terms, 'deposit_pct', q.deposit_pct,$q$;
begin
  if position(v_old in v_def) = 0 then
    raise exception 'get_public_quote: trecho de payment_terms não encontrado';
  end if;
  execute replace(v_def, v_old, v_new);
end
$patch$;

/* ------------------- Proposta do CRM grava a entrada ------------------- */

do $patch$
declare
  v_def text := replace(pg_get_functiondef('store.create_quote(jsonb,jsonb,text)'::regprocedure), chr(13), '');
begin
  if position(replace($q$    valid_until, contact_name, contact_email, contact_phone, source, idempotency_key
  )$q$, chr(13), '') in v_def) = 0 then
    raise exception 'create_quote: trecho da entrada não encontrado';
  end if;
  v_def := replace(v_def, replace($q$    valid_until, contact_name, contact_email, contact_phone, source, idempotency_key
  )$q$, chr(13), ''), replace($q$    valid_until, contact_name, contact_email, contact_phone, source, idempotency_key, deposit_pct
  )$q$, chr(13), ''));
  if position(replace($q$    c.name, c.email, c.phone, coalesce(nullif(p_quote->>'source',''), 'flow'), p_idempotency_key
  from$q$, chr(13), '') in v_def) = 0 then
    raise exception 'create_quote: trecho da entrada não encontrado';
  end if;
  v_def := replace(v_def, replace($q$    c.name, c.email, c.phone, coalesce(nullif(p_quote->>'source',''), 'flow'), p_idempotency_key
  from$q$, chr(13), ''), replace($q$    c.name, c.email, c.phone, coalesce(nullif(p_quote->>'source',''), 'flow'), p_idempotency_key,
    coalesce(nullif(p_quote->>'deposit_pct','')::smallint, 50)
  from$q$, chr(13), ''));
  execute v_def;
end
$patch$;

/* -------------------------------- Acesso -------------------------------- */

revoke all on function store._deposit_released(uuid, numeric, text, text, smallint) from public, anon, authenticated;
revoke all on function store.release_production_if_ready(uuid) from public, anon, authenticated;
revoke all on function store.order_amount_paid(uuid) from public, anon;
revoke all on function store.order_art_resolved(uuid) from public, anon;
revoke all on function store.can_waive_deposit() from public, anon;
revoke all on function store.order_release_status(uuid) from public, anon;
revoke all on function store.waive_item_art(uuid, text) from public, anon;
revoke all on function store.set_order_deposit(uuid, integer) from public, anon;
revoke all on function store.register_order_payment(uuid, numeric, text, text) from public, anon;
grant execute on function store.order_amount_paid(uuid) to authenticated, service_role;
grant execute on function store.order_art_resolved(uuid) to authenticated, service_role;
grant execute on function store.can_waive_deposit() to authenticated, service_role;
grant execute on function store.order_release_status(uuid) to authenticated, service_role;
grant execute on function store.waive_item_art(uuid, text) to authenticated, service_role;
grant execute on function store.set_order_deposit(uuid, integer) to authenticated, service_role;
grant execute on function store.register_order_payment(uuid, numeric, text, text) to authenticated, service_role;
grant execute on function store._deposit_released(uuid, numeric, text, text, smallint) to service_role;
grant execute on function store.release_production_if_ready(uuid) to service_role;

notify pgrst, 'reload schema';
