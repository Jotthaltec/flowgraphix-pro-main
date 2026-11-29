-- Reserva persistente para impedir cobranças concorrentes no Checkout Transparente.
create table store.mercado_pago_attempts (
  order_id uuid primary key references store.orders(id) on delete cascade,
  attempt_id uuid not null unique,
  provider_order_id text unique
);

alter table store.mercado_pago_attempts enable row level security;
revoke all on store.mercado_pago_attempts from public, anon, authenticated;
grant select, insert, update, delete on store.mercado_pago_attempts to service_role;
