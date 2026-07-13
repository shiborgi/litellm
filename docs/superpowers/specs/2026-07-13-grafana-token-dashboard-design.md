# Dashboard Grafana de consumo de tokens/custo por provider

Data: 2026-07-13
Status: aprovado, aguardando plano de implementação

## Objetivo

Visualizar em tempo real quantos tokens e quanto custo (USD) cada LLM está
consumindo através do gateway LiteLLM, agrupado pelos três clientes/providers
que hoje batem no proxy — Claude (sidecar `claude-proxy`), Codex (sidecar
`codex-proxy`) e OpenCode Zen Go — respeitando que cada assinatura upstream
tem suas próprias janelas de cota (5h / semanal / mensal), independentes do
range de tempo que o usuário escolher no Grafana.

## Contexto levantado

- `litellm-prometheus` já faz scrape de `/metrics` do LiteLLM (job `litellm`,
  `config/prometheus.yml.tpl`) e `litellm_settings.callbacks` já inclui
  `"prometheus"` em `config/config.yaml`.
- `litellm-grafana` já roda (`start.sh`), com datasources provisionados
  declarativamente em `config/grafana/provisioning/datasources/` — o volume
  inteiro `config/grafana/provisioning` já é montado em
  `/etc/grafana/provisioning` dentro do container. Não existe provisioning de
  dashboards ainda.
- Métricas relevantes expostas pelo LiteLLM (`/metrics`, confirmado via curl):
  `litellm_total_tokens_metric_total`, `litellm_input_tokens_metric_total`,
  `litellm_output_tokens_metric_total`, `litellm_spend_metric_total`. Todas
  trazem o label `model` com o slug upstream (ex: `claude-sonnet-5`,
  `gpt-5.6-sol`, `glm-5.2`).
- O label `requested_model` (alias, ex: `claude/sonnet-5`) **não** serve para
  agrupar por provider: a maioria dos modelos (Codex, OpenCode) é exposta sob
  o alias `claude/*` só para o model discovery do Claude Code funcionar (ver
  comentários em `config/config.yaml`). O agrupamento correto é por regex em
  cima do label `model` (upstream slug real).
- OpenCode Zen Go documenta oficialmente 3 janelas de cota por valor em
  dólares: 5 horas (US$12), semanal (US$30), mensal (US$60)
  (https://opencode.ai/docs/pt-br/go/). Claude Max e ChatGPT/Codex seguem
  padrão semelhante (sessão 5h + teto semanal). Decisão: usar o mesmo modelo
  de 3 janelas (5h / 7d / 30d) para os três providers, em vez de tentar
  cravar um número exato por provider sem fonte confirmada para todos.

## Não-objetivos

- Não cria container novo.
- Não busca dinamicamente o horário real de reset de cada assinatura nos
  sidecars (`claude-proxy`/`codex-proxy`/OpenCode) — nenhum deles expõe essa
  informação hoje. As janelas são contadores rolantes fixos (`increase(...[5h])`
  etc), não alinhados ao relógio de reset real de cada provider.
- Não altera portas, mounts ou argumentos de nenhum container (evita precisar
  recriar litellm ou grafana; só o volume de config muda).

## Arquitetura

Reaproveita a stack existente:

```
litellm (/metrics) --scrape--> litellm-prometheus --datasource--> litellm-grafana
```

Novos arquivos estáticos (nenhuma mudança em `start.sh`):

- `config/grafana/provisioning/dashboards/dashboards.yaml` — provider de
  dashboards do Grafana (`type: file`), apontando para
  `/etc/grafana/provisioning/dashboards/json`.
- `config/grafana/provisioning/dashboards/json/litellm-tokens.json` — o
  dashboard.

Como `start.sh` já monta `config/grafana/provisioning` inteiro, o Grafana
recarrega o provisioning por polling — não precisa recriar o container
`litellm-grafana` (mas um restart garante o carregamento imediato).

## Agrupamento por provider (regex sobre o label `model`)

| Provider | Regex sobre `model` | Exemplos |
|---|---|---|
| Claude | `claude-(sonnet-5\|opus-4-8\|haiku-4-5\|fable-5)$` | claude-sonnet-5, claude-opus-4-8, claude-haiku-4-5, claude-fable-5 |
| Codex | `gpt-5\.[456].*` | gpt-5.6-sol, gpt-5.6-terra, gpt-5.6-luna, gpt-5.5, gpt-5.4, gpt-5.4-mini |
| OpenCode | `glm-.*\|kimi-.*\|deepseek-.*\|mimo-.*\|minimax-.*\|qwen.*` | glm-5.2, kimi-k2.7-code, deepseek-v4-pro, deepseek-v4-flash, mimo-v2.5-pro, minimax-m3, qwen3.7-max |

Risco aceito: um `model_name` novo em `config/config.yaml` cujo slug upstream
não bate nenhum dos três padrões não aparece em nenhum grupo. Ajuste da regex
no JSON do dashboard é manual, junto da mudança em `config.yaml`.

## Layout do dashboard

Auto-refresh: 30s (scrape do Prometheus é 15s).

Uma linha (row) por provider (Claude / Codex / OpenCode), cada uma com:

1. **6 stat panels**: tokens e custo (USD) para as janelas 5h, 7d e 30d —
   `increase(litellm_total_tokens_metric_total{model=~"<regex>"}[5h])` (e
   variantes `[7d]`, `[30d]`, e a mesma estrutura para
   `litellm_spend_metric_total`). Essas janelas são fixas na query, não usam
   o time-range global do dashboard.
2. **1 gráfico de série temporal**: tokens ao longo do tempo (respeitando o
   time-range global do Grafana), empilhado por `model` dentro do grupo.
3. **1 tabela drilldown por modelo**: tokens de entrada/saída/total e custo
   por `model`, ordenada por consumo desc.

## Validação

- Adicionar check `[10]` em `test.sh`, seguindo o padrão dos checks
  existentes: `curl http://localhost:3000/api/search?query=LiteLLM` deve
  retornar HTTP 200 com resultado não vazio (dashboard provisionado).
- Validação manual: abrir `http://localhost:3000`, confirmar que os 3 blocos
  populam com dado real (gerar tráfego via `claude-code` key se necessário).

## Fora do escopo de doc

Não é um serviço novo — não atualiza inventário do README raiz,
`docs/architecture.md` nem a tabela de portas de `docs/operations.md` (sem
porta nova, sem container novo).
