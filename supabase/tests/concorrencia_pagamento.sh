#!/usr/bin/env bash
# Concorrência real: duas sessões confirmam o mesmo pagamento ao mesmo tempo.
# A primeira segura a transação por 3 s; a segunda espera o lock e devolve
# already=true. Prova que só existe um lançamento financeiro e uma auditoria.
# Roda no container do replay (scripts/db-replay.sh); limpa o que cria.
set -euo pipefail
export MSYS_NO_PATHCONV=1
CONTAINER="${REPLAY_CONTAINER:-printiflow_replay_pg}"
psql_q() { docker exec -i "$CONTAINER" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -tAq "$@"; }

ADMIN=00000000-0000-4000-8000-0000000003c1
ACT="select set_config('request.jwt.claims', json_build_object('sub','$ADMIN','role','authenticated')::text, false), set_config('request.jwt.claim.sub','$ADMIN', false);"

ORDER=$(psql_q <<SQL | tail -1
insert into auth.users (id, email) values ('$ADMIN', 'qa.conc@homolog.local') on conflict do nothing;
insert into store.profiles (id, role, full_name, email, active)
values ('$ADMIN', 'admin', 'QA conc', 'qa.conc@homolog.local', true)
on conflict (id) do update set role = 'admin', active = true;
insert into store.orders (status, payment_status, payment_method, subtotal, total, shipping_cost)
values ('aguardando_pagamento', 'pendente', 'pix', 10, 10, 0) returning id;
SQL
)

limpar() { psql_q -c "delete from store.activity_logs where entity_id = '$ORDER'; delete from store.orders where id = '$ORDER'; delete from store.profiles where id = '$ADMIN'; delete from auth.users where id = '$ADMIN';" >/dev/null; }
trap limpar EXIT

A=$(mktemp); B=$(mktemp)
psql_q > "$A" <<SQL &
$ACT
begin;
select store.confirm_order_payment('$ORDER', 'sessão A')->>'already';
select pg_sleep(3);
commit;
SQL
sleep 1
inicio=$(date +%s)
psql_q > "$B" <<SQL
$ACT
select store.confirm_order_payment('$ORDER', 'sessão B')->>'already';
SQL
espera=$(( $(date +%s) - inicio ))
wait

a=$(grep -E '^(true|false)$' "$A"); b=$(grep -E '^(true|false)$' "$B")
fin=$(psql_q -c "select count(*) from store.finance_entries where order_id = '$ORDER'")
aud=$(psql_q -c "select count(*) from store.activity_logs where entity_id = '$ORDER' and action = 'pagamento_confirmado'")
echo "A already=$a | B already=$b | B esperou ${espera}s | financeiro=$fin | auditoria=$aud"
[[ "$a" == false && "$b" == true && "$fin" == 1 && "$aud" == 1 && $espera -ge 1 ]] \
  && echo "concorrência: ok" || { echo "concorrência: FALHOU"; exit 1; }
