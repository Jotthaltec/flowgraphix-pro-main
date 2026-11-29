-- Reversão de 20261128170000: remove a reserva de tentativas do Checkout
-- Transparente. Antes, desligue o checkout (MERCADO_PAGO_ORDERS_ENV vazio):
-- sem a tabela, a tela de pagamento não abre e o pagamento volta a ser manual.
--   delete from supabase_migrations.schema_migrations where version = '20261128170000';
drop table if exists store.mercado_pago_attempts;
