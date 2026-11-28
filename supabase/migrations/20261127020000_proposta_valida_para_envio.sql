-- Proposta inválida não é enviada, aprovada nem convertida.
--
-- Amplia store.guard_quote_approval (20261002030000), que só exigia item e total
-- na aprovação/conversão:
--   * vale também para "enviado": proposta vazia ou zerada não chega ao cliente;
--   * item com quantidade <= 0 ou valor negativo bloqueia;
--   * validade vencida (data civil de São Paulo) bloqueia envio, aprovação e
--     conversão. Para reenviar uma proposta vencida, atualize a validade antes.
--
-- Como antes, só age quando o status muda e ignora orçamentos de demonstração.
-- Registros antigos (ex.: ORC-26-01004, aprovado sem itens) não são alterados:
-- seguem para revisão individual; aprovado → em_negociacao continua permitido.

create or replace function store.guard_quote_approval()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_verb text;
begin
  if new.status not in ('enviado', 'aprovado', 'convertido')
     or new.status is not distinct from old.status
     or new.is_demo is true then
    return new;
  end if;

  v_verb := case new.status when 'enviado' then 'envia-lo' else 'aprova-lo' end;

  -- Mesma ordem da versão anterior: valor, depois itens.
  if coalesce(new.total, 0) <= 0 then
    raise exception 'Defina o valor do orcamento antes de %.', v_verb using errcode = '22023';
  end if;
  if not exists (select 1 from store.quote_items i where i.quote_id = new.id) then
    raise exception 'Inclua ao menos um item no orcamento antes de %.', v_verb using errcode = '22023';
  end if;
  if exists (
    select 1 from store.quote_items i
    where i.quote_id = new.id
      and (coalesce(i.quantity, 0) <= 0 or coalesce(i.unit_price, 0) < 0 or coalesce(i.total_price, 0) < 0)
  ) then
    raise exception 'Ha item com quantidade ou valor invalido. Corrija antes de %.', v_verb using errcode = '22023';
  end if;
  if new.valid_until is not null and new.valid_until < v_today then
    raise exception 'Proposta vencida em %. Atualize a validade antes de %.',
      pg_catalog.to_char(new.valid_until, 'DD/MM/YYYY'), v_verb using errcode = '22023';
  end if;
  return new;
end;
$$;

-- O gatilho já existe (before update of status); recriado para deixar a
-- dependência explícita nesta migração.
drop trigger if exists tr_guard_quote_approval on store.quotes;
create trigger tr_guard_quote_approval
  before update of status on store.quotes
  for each row execute function store.guard_quote_approval();
