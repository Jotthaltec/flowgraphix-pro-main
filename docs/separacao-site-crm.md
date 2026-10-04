# Separação de responsabilidades: loja (Nexus-Printi) × CRM (Printiflow)

Levantamento de 04/10/2026. Atualize a matriz a cada tela migrada.

## Direção

| Dono | Responsabilidades |
|---|---|
| **Loja** | catálogo público, orçamento público, carrinho e checkout, conta do cliente (`/painel`), portal do revendedor (`/revenda`), configuração da vitrine (conteúdo, cupons, frete) |
| **CRM** | vendas, clientes, pedidos, produção, estoque, financeiro, fornecedores, administração e identidade da equipe |
| **Banco** | regras transacionais compartilhadas: `confirm_order_payment`, `set_order_shipment`, `update_order_status`, `cancel_order`, `change_quote_status`, `convert_quote_to_order`, `create_quote`, `create_order` (ver `banco-de-dados.md`) |

**Regra para funcionalidade nova:** recurso interno (equipe) nasce só no CRM.
`/admin` e `/vendas` da loja ficam congelados: só correção de bug e de
segurança até a tela migrar. Assim não surgem duas implementações concorrentes.
A regra de negócio vai para uma função do banco, para os dois lados usarem a mesma.

## Pré-requisito para qualquer redirecionamento: identidade da equipe

O acesso ao CRM vem de `public.company_members`. O gatilho
`store.sync_company_member_role` cria e atualiza o perfil da loja a partir
dele, mas **não existe o caminho inverso**: quem é promovido a vendedor ou
admin só em `/admin/usuarios` da loja não entra no CRM. Redirecionar uma tela
hoje deixaria essas pessoas sem ela.

Antes do primeiro redirecionamento:

1. listar perfis de equipe da loja sem membro no CRM (consulta só de leitura,
   com autorização para ler a produção):
   ```sql
   select p.id, p.role, p.email from store.profiles p
   where p.role in ('admin','vendedor','atendente','producao','financeiro') and p.active
     and not exists (select 1 from public.company_members m where m.user_id = p.id);
   ```
2. criar o membro no CRM para cada um (ou desativar quem não deve ter acesso);
3. `/admin/usuarios` deixa de atribuir papéis de equipe. Equipe passa a ser
   gerida no CRM; a loja continua gerindo cliente e revendedor.

## Matriz de equivalência

Classificação: **manter** no site · **migrar** para o CRM · **compartilhar**
(as duas pontas, com dono por parte) · **remover depois** · **sem equivalente**
(o CRM ainda não tem).

| Tela da loja | Equivalente no CRM | O que falta no CRM | Classificação |
|---|---|---|---|
| `/admin`, `/vendas` (painéis) | `/dashboard` | indicadores de vendedor (metas, tarefas do dia) | migrar |
| `/admin/pedidos`, `/vendas/pedidos` | `/pedidos` | — (lista, filtros e status já iguais) | migrar |
| `/admin/pedidos/[id]` | detalhe em `/pedidos` | decidir arte (aprovar/pedir ajuste) e enviar prova, link de pagamento, mensagens ao cliente, gerar OPs manualmente | migrar |
| `/admin/orcamentos`, `/vendas/orcamentos`, `/novo`, `/[id]` | `/orcamentos`, `/novo-orcamento`, `/custos` | montar item com opções e tiragens do catálogo da loja, PDF, envio com link público, pedido de desconto | migrar (unificar construtor) |
| `/admin/producao`, `/vendas/producao` | `/producao` (quadro da loja) | checklist da OP | migrar — **menor lacuna, primeira fatia** |
| `/admin/clientes`, `/vendas/clientes` | `/clientes` | conceder crédito | migrar |
| `/admin/financeiro` | `/financeiro` (só pagamento de pedido) | lançamentos, contas a pagar/receber, baixa | sem equivalente |
| `/admin/comissoes`, `/vendas/comissoes` | — | tudo | sem equivalente |
| `/admin/estoque`, `/vendas/estoque` | — (`/pedidos-compra` é compra) | itens e movimentações | sem equivalente |
| `/admin/funil`, `/vendas/funil`, `/[id]`, `/vendas/tarefas` | `/leads` (prospecção, outro conceito) | funil de oportunidades e atividades | sem equivalente |
| `/admin/atendimento`, `/vendas/atendimento` | — | chamados dos clientes (o cliente abre em `/painel/chamados`, que fica no site) | sem equivalente |
| `/admin/revendedores` | — | aprovação de revenda, limite de crédito | sem equivalente |
| `/admin/usuarios` | `/configuracoes` (equipe) | — | compartilhar: equipe no CRM, cliente/revendedor na loja |
| `/admin/produtos`, `/[id]`, `/novo`, `/categorias`, `/precos` | `/produtos`, `/produtos-site`, `/motor-produtos` | — | compartilhar: CRM é a fonte do catálogo; a loja edita produto próprio, vitrine e regras de preço |
| `/admin/relatorios` | `/relatorios` | conferir indicadores um a um | migrar |
| `/admin/logs` | — | leitura de `activity_logs` | migrar depois |
| `/admin/integracoes` | `/integracao-nexus` | — | compartilhar: saúde da sincronização no CRM; gateways da loja no site |
| `/admin/integracoes/fonte-de-dados` | aba em `/configuracoes` | — | manter, só leitura (ver abaixo) |
| `/admin/aprovacoes` | — | pedidos de desconto | compartilhar: avaliações ficam; descontos migram com orçamentos |
| `/admin/conteudo`, `/admin/cupons`, `/admin/configuracoes` | — | — | manter (vitrine e checkout) |
| `/painel/*`, `/revenda/*` | — | — | manter (portal do cliente e do revendedor) |

## `dados.origem` (fonte de dados)

A tela deixava escolher, por entidade, "só a loja", "só o Flow" ou "os dois",
com posse por registro. `public.data_mode` existe, mas **nenhum gatilho o
consulta**: a escolha era gravada e exibida sem efeito. Em 04/10/2026 a
interface saiu dos dois lados (formulário e ação removidos na loja, leitura
removida no CRM). As duas telas agora descrevem os fluxos reais, que são fixos:

| Entidade | Fluxo | Mecanismo |
|---|---|---|
| Produtos | CRM → loja | fila de publicação (`publish_crm_product`, gatilhos `tr_crm_*_changed`) |
| Clientes | nos dois sentidos | `tr_sync_customer_to_client`, `tr_sync_client_to_store_customer`, `tr_sync_new_client_to_store_customer` |
| Orçamentos | um cadastro só | `store.quotes`, lido e gravado pelos dois |
| Pedidos | loja → CRM | `tr_sync_order_to_crm` (espelho `public.orders`); produção devolve a situação (`tr_sync_order_from_production`) |

Sincronização bidirecional configurável não será implementada sem
especificação de conflitos, propriedade e auditoria. O registro
`dados.origem` em `store.settings` e a função `public.data_mode` ficam no banco
sem uso, candidatos à limpeza (Fase 7).

## Plano das próximas telas

Cada fatia: fechar a lacuna no CRM → conferir a equivalência com quem usa a
tela → redirecionar a rota da loja (`next.config.ts`, `redirects`) → retirar o
item de menu → remover a tela depois de um ciclo sem uso.

| # | Fatia | Lacuna a fechar no CRM | Depende de |
|---|---|---|---|
| 0 | Identidade da equipe | consulta + membros no CRM; `/admin/usuarios` sem papéis de equipe | autorização para ler a produção |
| 1 | Produção | checklist da OP | 0 |
| 2 | Pedidos | arte (decisão e prova), link de pagamento, mensagens, gerar OPs | 0 |
| 3 | Orçamentos | um construtor só, com opções/tiragens do catálogo, PDF e link público | 0 |
| 4 | Clientes | conceder crédito (via função do banco) | 0 |
| 5 | Financeiro, comissões, estoque, funil, atendimento | construir no CRM | 0 |

## Proteções

- `Nexus-Printi/src/app/panel-navigation.test.mjs`: todo item de menu de
  `/admin`, `/vendas`, `/revenda` e `/painel` aponta para uma página que existe;
  portal do cliente e do revendedor continuam no site.
- `Printiflow/src/lib/__tests__/sidebar-navigation.test.ts`: o mesmo para o menu do CRM.
- Nenhuma permissão mudou nesta fase. Nenhum redirecionamento foi criado: a
  equivalência de identidade (pré-requisito 0) ainda não existe.
