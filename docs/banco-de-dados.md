# Banco de dados: fonte única, ambientes e comandos seguros

A loja (Nexus-Printi) e o CRM (Printiflow) usam **o mesmo projeto Supabase**
(`gkbbzypdakjrvxwvfjlc`). O CRM ocupa o schema `public`, a loja o `store`, e
triggers e RPCs no banco fazem a ponte entre os dois. Um erro de migração ou um
script apontado para o lugar errado afeta os dois sistemas ao mesmo tempo.

## Fonte única de migrações

**`Printiflow/supabase/migrations` é a única fonte de migrações do banco.**

| | `Nexus-Printi/supabase` | `Printiflow/supabase` |
|---|---|---|
| Schema que cria | `public` (modelo da loja anterior a 01/08/2026) | `store` + `public` |
| Migrações | 5 arquivos, todos anteriores à unificação | histórico completo, até hoje |
| Replay, ensaio e rollback | não tem | `scripts/db-replay.sh`, `scripts/db-rehearsal.sh`, `supabase/rollback/` |
| Situação | **aposentado**: cada arquivo aborta se for executado | em uso |

Os SQL do site (`supabase/migrations/000*.sql`, `seed.sql`, `setup.sql`) ficam
no repositório só como histórico. Cada um começa com uma trava
(`\set ON_ERROR_STOP on` + `raise exception`) que aborta a execução no SQL
Editor e no `psql`. Rodá-los recriaria a loja em `public`, em cima das tabelas
do CRM.

Migração nova: sempre um arquivo novo em `Printiflow/supabase/migrations`,
mesmo quando a mudança é só da loja (`store`).

## Ambientes

Não existe projeto Supabase de homologação na nuvem (branching exige plano
pago). A regra é uma só, aplicada no código dos dois sistemas
(`Nexus-Printi/src/lib/supabase/environment.ts` e `Printiflow/src/lib/app-env.ts`):

> **O banco de produção só aceita gravação a partir do deploy de produção da Vercel.**

| Onde roda | Banco | Acesso |
|---|---|---|
| Deploy de produção (Vercel, `main`) | produção | leitura e escrita |
| Preview da Vercel (PR, outras branches) | produção | **somente leitura** |
| `next build` / `next start` / `vite build` local | produção | **somente leitura** |
| `next dev` / `vite dev` sem homologação | produção | **somente leitura** |
| `next dev` / `vite dev` com `.env.development.local` | Supabase local | leitura e escrita |
| Scripts de teste e massa de dados | Supabase local | leitura e escrita; recusam qualquer outro banco |

O modo somente leitura funciona assim:

- a chave administrativa (service role / secret key) não é usada: as funções
  que dependem dela respondem "operação administrativa indisponível";
- os clients Supabase recebem um `fetch` que devolve 403 para toda gravação
  (POST/PATCH/PUT/DELETE em tabelas, RPCs que não estão na lista de leitura,
  upload no Storage, cadastro e alteração de conta) sem chegar à rede. Login e
  renovação de sessão continuam funcionando;
- a tela avisa: faixa fixa no site e selo "somente leitura" no cabeçalho do CRM.

### Travas de build

- **Preview com chave administrativa é recusado.** Se `SUPABASE_SERVICE_ROLE_KEY`
  (ou `SUPABASE_SECRET_KEY`, no CRM) estiver definida no ambiente Preview da
  Vercel, a build falha com a mensagem "Build recusada".
- O deploy de produção do site só aceita o banco de produção.
- A build de produção do CRM só aceita a URL de produção (`productionBuildProblem`).

### Chave administrativa fora do Preview (feito em 28/11/2026)

Até 03/10/2026, os projetos `nexus-printi` e `printiflow` tinham
`SUPABASE_SERVICE_ROLE_KEY` no ambiente **Preview**. Em 28/11/2026 o valor das
entradas só-Preview foi esvaziado pela API da Vercel (as travas acima usam
`?.trim()`, então valor vazio conta como ausente); as entradas de Production
não foram tocadas. As entradas vazias ficaram com um comentário e podem ser
excluídas no painel (Settings → Environment Variables).

Se voltar a aparecer, a build de preview falha com "Build recusada".

## Homologação local

A jornada completa (pedido, pagamento, produção, financeiro) roda num Supabase
local com cópia da produção:

```bash
cd Printiflow
npx supabase start                                  # stack local (Docker)
bash scripts/homolog-local.sh refresh <dump>        # carrega a cópia (faz backup antes)
bash scripts/homolog-local.sh status
```

O site e o CRM apontam para ela com `.env.development.local` (só vale em
`next dev` / `vite dev`). Roteiro e login local: `scripts/homolog-local.sh` e
`scripts/homolog-e2e/`.

## Operações canônicas (site e CRM)

Jornadas que mexem em mais de uma tabela passam por uma função do banco: uma
transação, linha travada com `FOR UPDATE` (chamadas concorrentes esperam a vez),
permissão checada no banco, histórico gravado e repetição sem efeito. Site e
CRM chamam a mesma função; nenhuma tela grava essas tabelas direto.

| Jornada | Função | Repetição | Histórico |
|---|---|---|---|
| Confirmar pagamento | `store.confirm_order_payment(pedido, obs)` | `already: true`, nada muda | `order_status_history` + `activity_logs` |
| Pagamento no Financeiro do CRM | `store.crm_set_order_payment` → chama a de cima para "pago" | idem | idem |
| Envio e rastreio | `store.set_order_shipment(pedido, código, transportadora, url)` | `changed: false` | `activity_logs` |
| Situação do pedido | `store.update_order_status(pedido, situação, obs)` | — | `order_status_history` |
| Cancelamento | `store.cancel_order(pedido, motivo)` | `already: true` | `order_status_history` |
| Situação do orçamento | `store.change_quote_status(orçamento, situação, obs)` | `changed: false` | `quote_history` |
| Orçamento → pedido | `store.convert_quote_to_order(orçamento)` | `reused: true` | `quote_history` |
| Cobrança no provedor | `store.register_gateway_charge(pedido, provedor, id, link)` | reaproveita a cobrança pendente | — |
| Pagamento pelo webhook | `store.apply_gateway_payment(provedor, pedido, pagamento, situação, valor, moeda)` (só `service_role`) | `already: true` | `order_status_history` + `activity_logs` + `integration_events` |

Regras (aprovadas em 03/10/2026):

- **Pagamento:** a situação só avança para "pago" a partir de pedido recebido,
  aguardando pagamento ou pagamento em análise; pedido adiante mantém a
  situação; pedido cancelado recusa. O lançamento financeiro vem do gatilho
  `store.post_finance_entry`, na mesma transação.
- **Pagamento pelo provedor:** só `approved` com valor igual ao total confirma;
  divergência ou pedido cancelado viram falha para revisão; estorno de pedido
  pago só marca a cobrança e pede revisão (ver `Nexus-Printi/docs/integracoes.md`).
- **Envio:** o código é sempre gravado (vazio limpa); transportadora e URL
  ausentes mantêm o que já existe, vazias limpam.
- **Orçamento:** matriz em `store.quote_transition_allowed`, imposta também por
  gatilho (vale para UPDATE direto). `convertido` só pela conversão em pedido e
  é final. O cliente só responde (aprovar, recusar, negociar) proposta enviada e
  dentro da validade; o resto é da equipe e de quem montou o orçamento.
- **Proposta válida** (`store.guard_quote_approval`, 20261127020000): para virar
  `enviado`, `aprovado` ou `convertido`, o orçamento precisa de total maior que
  zero, ao menos um item, nenhum item com quantidade ≤ 0 ou valor negativo e
  validade não vencida (data civil de São Paulo). Demonstrações são isentas.
  Aprovado inválido de antes da regra (ex.: ORC-26-01004) volta para
  `em_negociacao` e é revisto um a um; a loja mostra "Reabrir para ajuste". A
  tela espelha a regra em `Nexus-Printi/src/lib/quote-rules.ts`.
- **Ciclo da proposta** (20261129010000): toda comparação de validade usa a
  data civil de São Paulo (`store.today_sp()`); a proposta vale até o fim do
  último dia. O link público (`store.get_public_quote`) abre qualquer proposta
  que não seja rascunho: vencida, respondida ou convertida aparece em modo
  leitura, e o RPC devolve `can_respond`. Proposta aguardando resposta e
  vencida vira `expirado` (com histórico, uma vez) ao ser aberta e pelo
  agendamento diário `store-expire-overdue-quotes` (03:05 de Brasília). O
  aceite congela a proposta: aprovado pode virar pedido depois do vencimento, e
  o pedido usa os valores gravados nos itens do orçamento, nunca o catálogo
  atual. Teste: `supabase/tests/32_ciclo_da_proposta.sql`.
- **Regras comerciais** (20261129020000, decididas em 28/11/2026):
  - *Aceite gera o pedido*: `respond_public_quote` converte na hora, em nome de
    quem emitiu a proposta (`created_by`, senão `seller_id`); o pedido nasce
    `aguardando_pagamento`. Sem emissor ativo ou com falha, o aceite fica
    registrado (`conversao_pendente` no histórico) e a equipe converte.
  - *Alçada de desconto*: desconto (% do subtotal) acima de
    `seller_profiles.discount_limit_pct` de quem criou a proposta só é
    enviado depois de `store.approve_quote_discount` (admin). Pedido de
    aprovação: `store.request_quote_discount_approval` (avisa os admins).
    Admin não tem limite; revendedor não passa por alçada; sem limite
    cadastrado = 0. Aumentar o desconto depois da aprovação pede nova aprovação.
  - *Balcão*: caixa aberto é opcional; com caixa do operador, a venda recebida
    entra nele.
  - *Saída do pedido*: `enviado`, `entregue` e `concluido` exigem pagamento
    confirmado (`tr_guard_order_release`); `faturado` (venda a prazo aprovada
    para revenda) é a exceção.
  Teste: `supabase/tests/33_regras_comerciais.sql`.
- **Liberação para produção** (20261130010000, decidida em 29/11/2026): o
  pedido só entra em produção (`aprovado_producao` em diante, ou OP criada à
  mão) com **arte resolvida** e **entrada paga**. Gatilhos
  `tr_guard_production_release` (pedido) e `tr_guard_production_order_insert`
  (OP) recusam com `22023` dizendo o que falta.
  - *Entrada*: `deposit_pct` de 0, 50 ou 100% na proposta e no pedido. O pedido
    herda da proposta; sem proposta, compra do cliente (loja, painel, revenda,
    marketplace) é 100% e venda da equipe (vendedor, WhatsApp, balcão) é 50%.
    0% só com admin ou `seller_profiles.can_waive_deposit`. Faturado conta como
    pago. Alterar: `store.set_order_deposit` (antes da produção).
  - *Pagamento parcial*: `store.register_order_payment` grava a parte paga como
    lançamento `pago`, abate a cobrança pendente e deixa o pedido em
    `processando`; quitar o saldo cai na baixa normal (`_apply_order_payment`),
    sem contar em dobro. "Entrada paga" do Financeiro do CRM registra 50%.
    Para sair (envio/entrega) continua valendo 100% pago.
  - *Arte resolvida*: cada item com prova `aprovada` ou `dispensada`
    (`store.waive_item_art`, equipe, motivo obrigatório). A equipe pode
    registrar a aprovação dada por WhatsApp/telefone: `art_approvals.on_behalf`
    fica `true`, `decided_by` é quem registrou e a nota é obrigatória.
  - *Liberação automática*: aprovar a arte, dispensar, pagar ou mudar a entrada
    chama `store.release_production_if_ready`, que passa o pedido para
    `aprovado_producao` (e a OP nasce). Arte pronta sem entrada vira
    `aguardando_pagamento`. Balcão lançado já pago com produção imediata
    dispensa a prova no próprio `create_order`.
  - Situação para as telas: `store.order_release_status` (equipe ou dono).
  Teste: `supabase/tests/34_liberacao_producao.sql`.
- **Status do produto no Flow × loja:** a publicação grava
  `store.products.active = (status = 'Ativo')`. Produto publicado precisa estar
  `Ativo` no Flow, senão a próxima republicação (inclusive pela fila) o tira do
  ar. A migração 20261127010000 alinhou 68 itens que estavam ativos na loja e em
  `Rascunho` no Flow, sem republicar e sem renovar `updated_at`.

Erros têm código e mensagem curta para o usuário: `42501` sem permissão,
`P0002` não encontrado, `22023` operação inválida. As telas mostram só esses
(`rpcErrorMessage`, em `src/lib/rpc-error.ts` nos dois projetos); o resto vira
mensagem genérica.

Testes: `supabase/tests/31_proposta_valida_para_envio.sql` (envio, aprovação,
reabertura e demonstração), `supabase/tests/27_operacoes_transacionais.sql` (sucesso, repetição,
falha forçada com rollback, permissão, transições válidas e inválidas) e
`bash supabase/tests/concorrencia_pagamento.sh` (duas sessões reais confirmando
o mesmo pagamento; roda no container do replay).

## Procedimento de migração

1. **Backup lógico** da produção antes de qualquer migração, guardado fora do
   repositório (contém dados reais):
   ```bash
   pg_dump --dbname="$SUPABASE_DB_URL" --schema=store --schema=public \
     --schema=private --format=custom --no-owner \
     --file=../backups/producao-$(date +%Y%m%d-%H%M%S).dump
   ```
2. **Ensaio sobre a cópia**, num container descartável:
   ```bash
   bash scripts/db-rehearsal.sh restore ../backups/<dump>
   bash scripts/db-rehearsal.sh apply supabase/migrations/<nova>.sql
   bash scripts/db-rehearsal.sh test
   ```
3. **Replay do histórico** em banco limpo: `bash scripts/db-replay.sh --fresh`.
4. **Rollback escrito antes de aplicar**: `supabase/rollback/<migração>.down.sql`,
   ensaiado também (`db-rehearsal.sh apply supabase/rollback/<...>.down.sql`).
5. **Aplicar em produção**, com o backup do passo 1 em mãos, pelo caminho em
   uso (`npx supabase db push --db-url "$SUPABASE_DB_URL"` a partir de
   `Printiflow/`, ou `apply_migration` do MCP). Sempre com autorização explícita.

### Rollback

- Mudança de schema: aplicar o `.down.sql` correspondente em `supabase/rollback/`.
- Perda de dados: restaurar o dump do passo 1 (`pg_restore`), schema por schema,
  depois de avaliar o que entrou em produção desde o backup.
- Mudança de código (estas travas): `git revert` do commit; nada no banco depende delas.

## Comandos do site (Nexus-Printi)

| Comando | Situação |
|---|---|
| `db:reset`, `db:rebuild` | aposentado: apagava o schema `public` (do CRM). O código destrutivo saiu do arquivo |
| `db:migrate`, `db:setup-sql`, `db:verify` | aposentados: schema antigo da loja em `public` |
| `deploy` | aposentado: FTP sem criptografia que enviava o `.env.local` para `public_html`. O site é publicado pela Vercel |
| `db:inspect` | só lê; mostra o schema `public` |
| `fluxo:grafica` | só no Supabase local (lê `.env.development.local`); `fluxo:preflight` só lê e roda em qualquer banco |
| `migracao:ensaio` | só no Supabase local (já recusava host remoto) |
| `node scripts/db-e2e.mjs` | só no Supabase local |
| `node scripts/create-admin.mjs` | em produção exige `--confirmar-producao` |

Os scripts que gravam passam por `Nexus-Printi/scripts/db-guard.mjs`, que
classifica o alvo (URL da API ou string de conexão do pooler) sem nunca
imprimir usuário ou senha.
