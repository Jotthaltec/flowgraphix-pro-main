-- Republicar um produto retirado limpa os marcadores da retirada sem depender
-- da passagem do tempo.
--
-- A versao anterior detectava a republicacao comparando synced_at com o valor
-- anterior. Como now() e constante dentro de uma transacao PostgreSQL, uma
-- retirada e republicacao na mesma transacao podia reativar o produto sem
-- limpar unpublished_at, withdrawn_reason e withdrawn_by. O publicador ja
-- sinaliza a operacao com app.publishing_product; esse e o evento canonico.

create or replace function store.crm_republish_unarchives()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.sync_origin = 'crm'
     and new.active
     and (old.archived_at is not null or old.unpublished_at is not null)
     and coalesce(pg_catalog.current_setting('app.publishing_product', true), '') = 'on' then
    new.archived_at := null;
    new.unpublished_at := null;
    new.withdrawn_reason := null;
    new.withdrawn_by := null;
  end if;
  return new;
end;
$$;

revoke all on function store.crm_republish_unarchives() from public, anon, authenticated;

