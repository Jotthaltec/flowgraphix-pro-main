-- Desfaz 20261130010000_liberacao_producao.sql.
-- Itens com arte dispensada voltam como aprovada (a regra antiga não conhece a dispensa).
-- Pagamentos parciais já registrados continuam em store.payments.
begin;

drop trigger if exists tr_guard_production_release on store.orders;
drop trigger if exists tr_guard_production_order_insert on store.production_orders;
drop trigger if exists tr_set_order_deposit_default on store.orders;
drop trigger if exists tr_guard_quote_deposit on store.quotes;
drop trigger if exists tr_stamp_art_approval on store.art_approvals;

CREATE OR REPLACE FUNCTION store.apply_art_decision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_pendentes integer;
begin
  -- Decisão sem item aponta para o pedido inteiro (é como o link público age).
  if new.order_item_id is not null then
    update store.order_items
       set art_status = new.status
     where id = new.order_item_id
       and art_status is distinct from new.status;
  else
    update store.order_items
       set art_status = new.status
     where order_id = new.order_id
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

  select count(*)
    into v_pendentes
    from store.order_items
   where order_id = new.order_id
     and art_status <> 'aprovada';

  if v_pendentes = 0 then
    update store.orders
       set status = 'aprovado_producao'
     where id = new.order_id
       and status not in ('cancelado', 'concluido', 'entregue')
       and status is distinct from 'aprovado_producao';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION store._apply_order_payment(p_order_id uuid, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION store.crm_set_order_payment(p_order_id uuid, p_crm_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

do $patch$
declare
  v_def text := replace(pg_get_functiondef('store.create_order(jsonb,jsonb,text)'::regprocedure), E'\r', '');
  v_new text := E'    if v_create_production then\n'
    || E'      -- Lançado já para produzir (balcão pago): a prova fica dispensada (20261130010000).\n'
    || E'      update store.order_items\n'
    || E'         set art_status = ''dispensada'', art_waived_reason = ''Produção imediata no lançamento do pedido.'',\n'
    || E'             art_waived_by = v_actor, art_waived_at = now()\n'
    || E'       where id = v_item_id;\n'
    || E'      insert into store.production_orders (';
  v_old text := E'    if v_create_production then\n      insert into store.production_orders (';
begin
  if position(v_new in v_def) = 0 then
    raise exception 'create_order: trecho de 20261130010000 não encontrado';
  end if;
  execute replace(v_def, v_new, v_old);
end
$patch$;

do $patch$
declare
  v_def text := replace(pg_get_functiondef('store.get_public_quote(text)'::regprocedure), E'\r', '');
  v_old text := $q$'payment_terms', q.payment_terms, 'deposit_pct', q.deposit_pct,$q$;
begin
  if position(v_old in v_def) = 0 then
    raise exception 'get_public_quote: trecho de 20261130010000 não encontrado';
  end if;
  execute replace(v_def, v_old, $q$'payment_terms', q.payment_terms,$q$);
end
$patch$;

do $patch$
declare
  v_def text := replace(pg_get_functiondef('store.create_quote(jsonb,jsonb,text)'::regprocedure), chr(13), '');
begin
  if position(replace($q$    valid_until, contact_name, contact_email, contact_phone, source, idempotency_key, deposit_pct
  )$q$, chr(13), '') in v_def) = 0 then
    raise exception 'create_quote: trecho de 20261130010000 não encontrado';
  end if;
  v_def := replace(v_def, replace($q$    valid_until, contact_name, contact_email, contact_phone, source, idempotency_key, deposit_pct
  )$q$, chr(13), ''), replace($q$    valid_until, contact_name, contact_email, contact_phone, source, idempotency_key
  )$q$, chr(13), ''));
  if position(replace($q$    c.name, c.email, c.phone, coalesce(nullif(p_quote->>'source',''), 'flow'), p_idempotency_key,
    coalesce(nullif(p_quote->>'deposit_pct','')::smallint, 50)
  from$q$, chr(13), '') in v_def) = 0 then
    raise exception 'create_quote: trecho de 20261130010000 não encontrado';
  end if;
  v_def := replace(v_def, replace($q$    c.name, c.email, c.phone, coalesce(nullif(p_quote->>'source',''), 'flow'), p_idempotency_key,
    coalesce(nullif(p_quote->>'deposit_pct','')::smallint, 50)
  from$q$, chr(13), ''), replace($q$    c.name, c.email, c.phone, coalesce(nullif(p_quote->>'source',''), 'flow'), p_idempotency_key
  from$q$, chr(13), ''));
  execute v_def;
end
$patch$;

drop function if exists store.guard_production_release();
drop function if exists store.guard_production_order_insert();
drop function if exists store.set_order_deposit_default();
drop function if exists store.guard_quote_deposit();
drop function if exists store.stamp_art_approval();
drop function if exists store.waive_item_art(uuid, text);
drop function if exists store.set_order_deposit(uuid, integer);
drop function if exists store.register_order_payment(uuid, numeric, text, text);
drop function if exists store.order_release_status(uuid);
drop function if exists store.release_production_if_ready(uuid);
drop function if exists store._deposit_released(uuid, numeric, text, text, smallint);
drop function if exists store.order_art_resolved(uuid);
drop function if exists store.order_amount_paid(uuid);
drop function if exists store.can_waive_deposit();

update store.order_items set art_status = 'aprovada' where art_status = 'dispensada';
alter table store.order_items drop constraint if exists order_items_art_status_check;
alter table store.order_items
  add constraint order_items_art_status_check check (art_status in (
    'pendente', 'em_analise', 'aguardando_aprovacao', 'aprovada', 'reprovada', 'alteracao_solicitada'));
alter table store.order_items
  drop column if exists art_waived_reason,
  drop column if exists art_waived_by,
  drop column if exists art_waived_at;
alter table store.art_approvals drop column if exists on_behalf;
alter table store.seller_profiles drop column if exists can_waive_deposit;
alter table store.orders drop column if exists deposit_pct;
alter table store.quotes drop column if exists deposit_pct;

notify pgrst, 'reload schema';
commit;
