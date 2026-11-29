-- Reversao de 20261128010000: volta a detectar a republicacao por synced_at.
--   psql "$SUPABASE_DB_URL" -1 -v ON_ERROR_STOP=1 -f <este arquivo>
--   delete from supabase_migrations.schema_migrations where version = '20261128010000';

create or replace function store.crm_republish_unarchives()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.sync_origin = 'crm' and new.synced_at is distinct from old.synced_at
     and (old.archived_at is not null or old.unpublished_at is not null) then
    new.archived_at := null;
    new.unpublished_at := null;
    new.withdrawn_reason := null;
    new.withdrawn_by := null;
  end if;
  return new;
end;
$$;

revoke all on function store.crm_republish_unarchives() from public, anon, authenticated;

