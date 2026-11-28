-- Produto publicado e ativo na loja volta a ser "Ativo" no Flow.
--
-- Auditoria de 27/11/2026: 68 produtos estavam ativos na loja (store.products.active)
-- mas com status "Rascunho" no Flow. Dois efeitos:
--   1. Os construtores de orçamento do Flow só listam status "Ativo"; "Adesivo
--      Personalizado" retornava "Nenhum produto encontrado".
--   2. A publicação grava active = (status = 'Ativo'). Qualquer republicação desses
--      itens, inclusive pela fila automática, os tiraria do ar na loja.
--
-- A correção é só de metadado: app.publishing_product = 'on' (local à transação)
-- faz store.enqueue_product_sync ignorar a mudança, então nada é republicado,
-- nenhum item vira "stale" e as opções editadas na loja ficam intactas.
-- Produtos inativos, arquivados ou despublicados na loja não são tocados.
--
-- updated_at fica como estava: store.product_sync_state compara essa coluna com a
-- última publicação, e um carimbo novo faria os 68 itens aparecerem como
-- "alterado no Flow" no painel de sincronização.

alter table public.products disable trigger products_set_updated_at;

do $$
declare
  v_count integer;
begin
  perform pg_catalog.set_config('app.publishing_product', 'on', true);

  update public.products p
     set status = 'Ativo'
    from store.products s
   where s.crm_id = p.id
     and s.sync_origin = 'crm'
     and s.active
     and s.archived_at is null
     and s.unpublished_at is null
     and p.status = 'Rascunho';
  get diagnostics v_count = row_count;

  perform pg_catalog.set_config('app.publishing_product', 'off', true);
  raise notice 'Produtos alinhados para Ativo: %', v_count;
end;
$$;

alter table public.products enable trigger products_set_updated_at;
