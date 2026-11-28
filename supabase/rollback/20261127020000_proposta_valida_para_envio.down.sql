-- Desfaz 20261127020000_proposta_valida_para_envio.sql: volta a trava de 20261002030000
-- (só aprovação/conversão, exige total > 0 e ao menos um item).

create or replace function store.guard_quote_approval()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status in ('aprovado', 'convertido')
     and new.status is distinct from old.status
     and new.is_demo is not true then
    if coalesce(new.total, 0) <= 0 then
      raise exception 'Defina o valor do orcamento antes de aprova-lo.' using errcode = '22023';
    end if;
    if not exists (select 1 from store.quote_items i where i.quote_id = new.id) then
      raise exception 'Inclua ao menos um item no orcamento antes de aprova-lo.' using errcode = '22023';
    end if;
  end if;
  return new;
end;
$$;
