# LiteLLM no Apple Containers

Stack do LiteLLM rodando no [Apple `container`](https://github.com/apple/container),
com **6 containers separados** na rede `litellm`:

| Container            | Imagem                                         | Porta host          | Papel                              |
|----------------------|------------------------------------------------|---------------------|------------------------------------|
| `litellm-postgres`   | `postgres:16-alpine`                           | `5433`              | Banco (keys, logs, spend)          |
| `litellm`            | `ghcr.io/berriai/litellm-database:main-stable` | `4000`              | Proxy / gateway LLM + UI           |
| `litellm-prometheus` | `prom/prometheus:latest`                       | `9090`              | Coleta métricas do LiteLLM         |
| `litellm-otel`       | `otel/opentelemetry-collector-contrib`         | `4317`, `4318`      | Recebe traces OTLP do LiteLLM      |
| `litellm-tempo`      | `grafana/tempo:2.6.1`                          | `3200`, `4327`      | Backend de traces (armazena/consulta) |
| `litellm-grafana`    | `grafana/grafana:11.3.0`                        | `3000`              | UI de métricas + traces            |

Toda a comunicação **entre** containers passa pelo gateway da rede
(`192.168.65.1`) + porta publicada no host — nunca pelo IP interno de um
container (que muda a cada restart no Apple `container`). Ver
[Rede: gateway, não IP de container](#rede-gateway-não-ip-de-container). Por isso o
Postgres publica `5433` e o Tempo publica `4327` (além do `3200`). O Prometheus faz
scrape do endpoint `/metrics` do LiteLLM autenticando com o master key.

**Traces:** o LiteLLM exporta traces OTLP (callback `otel`) para o
`litellm-otel` (OpenTelemetry Collector), que os encaminha para o `litellm-tempo`
(Grafana Tempo). Fluxo: **LiteLLM → OTel Collector → Tempo**. Detalhes na seção
[Observabilidade](#observabilidade-métricas--traces).

## Uso

```bash
cp .env.example .env   # depois preencha os segredos (senhas, keys)
./start.sh             # cria rede, volumes e sobe os 6 containers (idempotente)
./stop.sh              # para e remove os containers (dados preservados nos volumes)
./test.sh              # smoke test: valida cada hop da rede + health
```

Depois de subir:

- **LiteLLM UI:** http://localhost:4000/ui — login `admin` + `LITELLM_MASTER_KEY` do `.env`
- **API (OpenAI-compatible):** http://localhost:4000/v1 — header `Authorization: Bearer <LITELLM_MASTER_KEY>`
- **Grafana:** http://localhost:3000 — login `admin` + `GRAFANA_ADMIN_PASSWORD` do `.env`
- **Prometheus:** http://localhost:9090
- **Tempo (API de traces):** http://localhost:3200

## OpenCode Go (gateway upstream)

O LiteLLM está configurado para consumir a assinatura
[OpenCode Go](https://opencode.ai/docs/go) ($10/mês) como provider upstream. Os
modelos aparecem no LiteLLM com o prefixo `go/` (ex: `go/glm-5.2`,
`go/deepseek-v4-pro`) e são roteados para o endpoint OpenAI-compatível da
assinatura: `https://opencode.ai/zen/go/v1/chat/completions`.

Modelos configurados (família `/chat/completions` do Go): `go/glm-5.2`,
`go/glm-5.1`, `go/kimi-k2.7-code`, `go/kimi-k2.6`, `go/deepseek-v4-pro`,
`go/deepseek-v4-flash`, `go/mimo-v2.5`, `go/mimo-v2.5-pro`.

**Provider `hosted_vllm/` (dois endpoints):** cada modelo `go/` é declarado com o
provider `hosted_vllm/` (OpenAI-compatível genérico), e não `openai/`. Assim ele
atende os **dois** formatos:

- `POST /v1/chat/completions` — formato OpenAI.
- `POST /v1/messages` — formato Anthropic (para clientes que falam o protocolo do
  Claude, como agentes sobre o Claude Agent SDK).

O motivo: no endpoint `/v1/messages`, o LiteLLM converte a requisição para o
upstream. Com o provider `openai/` ele converteria para a **Responses API**
(`/responses`), que **não existe** no OpenCode Go → `404`. Com `hosted_vllm/` a
conversão vai para `/chat/completions`, que o Go implementa. Foi assim que o
caminho Anthropic passou a funcionar.

Testar o formato Anthropic (`/v1/messages`):

```bash
source .env
curl -s http://localhost:4000/v1/messages \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -H "anthropic-version: 2023-06-01" \
  -d '{"model":"go/glm-5.2","max_tokens":600,"messages":[{"role":"user","content":"ping"}]}' | jq .
```

Requer a key da assinatura: assine em https://opencode.ai/auth, copie a chave e
preencha `OPENCODE_ZEN_API_KEY` no `.env`, depois rode `./start.sh` de novo. Como
é assinatura, as chamadas vêm com `estimated_cost: 0` (não é pay-per-use).

**Cuidado com o endpoint:** o gateway pay-per-use do Zen é `/zen/v1` (precisa de
saldo/billing); a assinatura Go é `/zen/go/v1` (coberta pela mensalidade). São
endpoints diferentes — usar o errado dá `Insufficient balance`.

Os modelos `minimax-*` e `qwen*` do Go usam o endpoint `/messages` (protocolo
Anthropic), que o provider `openai/` do LiteLLM não fala, e ficaram de fora.

Testar:

```bash
source .env
curl -s http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -d '{"model":"go/glm-5.2","messages":[{"role":"user","content":"ping"}]}' | jq .
```

## Configuração

- **`.env`** — segredos (senha do Postgres, master/salt key, chave do provedor).
  Preencha `OPENCODE_ZEN_API_KEY` (assinatura OpenCode Go), depois rode
  `./start.sh` de novo. Para adicionar outros provedores, declare a env no
  `start.sh` (bloco do container `litellm`) e referencie via `os.environ/` no
  `config.yaml`.
- **`config/config.yaml`** — lista de modelos e settings do proxy (callback do
  Prometheus habilitado aqui).
- **`config/prometheus.yml.tpl`** — template do Prometheus. O `start.sh` injeta o
  gateway (`__GW__`) e o master key, gerando `config/prometheus.yml`.
- **`config/otel-collector.yaml.tpl`** — template do OTel Collector. O `start.sh`
  injeta o gateway, gerando `config/otel-collector.yaml`.
- **`config/tempo.yaml`** — config do Grafana Tempo (receivers OTLP + storage local).

No `.gitignore`: `.env`, os três configs gerados (`prometheus.yml`,
`otel-collector.yaml`, `datasources.yaml`) e `.claude/settings.local.json`. Copie
`.env.example` para `.env` e preencha antes de subir.

## Usuários e chaves

O LiteLLM guarda usuários e virtual keys no Postgres. Gerencie pela admin API
autenticando com o `LITELLM_MASTER_KEY`:

```bash
source .env

# criar usuário
curl -s -X POST http://localhost:4000/user/new \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -d '{"user_id":"hermes","user_role":"internal_user"}' | jq .

# gerar uma virtual key nomeada para esse usuário
curl -s -X POST http://localhost:4000/key/generate \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" \
  -d '{"user_id":"hermes","key_alias":"hermes"}' | jq '{key, key_alias, user_id}'

# listar keys de um usuário / deletar uma key
curl -s "http://localhost:4000/user/info?user_id=hermes" -H "Authorization: Bearer $LITELLM_MASTER_KEY" | jq '.keys[].key_alias'
curl -s -X POST http://localhost:4000/key/delete -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H "Content-Type: application/json" -d '{"keys":["sk-..."]}' | jq .
```

A key só é exibida no momento da criação (não é recuperável, só rotacionável).
`models: []` numa key libera todos os modelos; passe uma lista para restringir. O
cliente usa a key como `Authorization: Bearer sk-...` contra
`http://localhost:4000` (host) ou `http://192.168.65.1:4000` (gateway, de outro
container). A UI/admin usa o próprio `LITELLM_MASTER_KEY`.

## Observabilidade (métricas + traces)

**Métricas (Prometheus):** o LiteLLM expõe `/metrics`; o `litellm-prometheus`
faz scrape autenticado. Séries `litellm_*` (requisições, gasto, latência)
aparecem após o primeiro tráfego. UI/consulta em http://localhost:9090.

**Traces (OpenTelemetry → Tempo):** habilitado via `callbacks: ["prometheus",
"otel"]` no `config.yaml` mais as env vars `OTEL_EXPORTER=otlp_http` e
`OTEL_ENDPOINT=http://<otel-ip>:4318` passadas ao container do LiteLLM. O pipeline:

```
LiteLLM ──OTLP/http──▶ OTel Collector ──OTLP/grpc──▶ Tempo
 (callback otel)        (litellm-otel)                (litellm-tempo)
```

Cada requisição vira um trace com a árvore interna do LiteLLM (`Received Proxy
Server Request` → `proxy_pre_call` → `litellm_request` → `router` →
`raw_gen_ai_request` → `batch_write_to_db`).

Consultar traces direto na API do Tempo:

```bash
# quantos spans o Tempo já ingeriu
curl -s http://localhost:3200/metrics | grep tempo_distributor_spans_received_total

# últimos traces (TraceQL vazio {} = todos)
curl -s 'http://localhost:3200/api/search?q=%7B%7D&limit=5' | jq '.traces'

# um trace específico por ID
curl -s http://localhost:3200/api/traces/<traceID> | jq .
```

**UI (Grafana):** o `litellm-grafana` sobe com dois datasources já
provisionados — **Tempo** (traces, default) e **Prometheus** (métricas). Acesse
http://localhost:3000 (login `admin` / `GRAFANA_ADMIN_PASSWORD` do `.env`) e vá em
*Explore* → datasource **Tempo** → *Search* para navegar os traces, ou datasource
**Prometheus** para as métricas `litellm_*`. As URLs dos datasources apontam para
o gateway, injetado no boot (`datasources.yaml.tpl` → `.yaml`). Ver
[Rede: gateway, não IP de container](#rede-gateway-não-ip-de-container).

> Nota: o Tempo está fixado em `2.6.1` de propósito. O `latest` é um build novo
> com schema de config incompatível (os campos `ingester`/`compactor` deixaram
> de ser top-level), que rejeita a config clássica deste repo.

## Detalhes de implementação (Apple Containers)

Diferenças em relação ao Docker que exigiram ajustes:

- **`PGDATA` em subdiretório** — o volume ext4 monta com um `lost+found`, e o
  `initdb` do Postgres recusa diretório não-vazio. Por isso `PGDATA=/var/lib/postgresql/data/pgdata`.
- **`--memory 4g` no LiteLLM** — com o default de 1 GB o processo levava OOM-kill
  no boot.
- **Ownership do volume do Prometheus** — o volume nasce como `root`, mas o
  Prometheus roda como `nobody`; o `start.sh` faz um `chown` antes de subir.
- **Rede via gateway** — não há DNS entre containers, e o IP de cada container
  muda a cada restart. Em vez de descobrir/injetar IP de container (que quebra no
  próximo restart), tudo passa pelo gateway da rede + porta publicada. Ver abaixo.

## Rede: gateway, não IP de container

O Apple `container` **não** resolve nomes de container por DNS (o
`container system dns` da v1.0.0 não popula registros) e dá **IP novo a cada
restart**. Um IP de container gravado numa config/env morre quando aquele
container reinicia sozinho — foi o bug que derrubava o Prometheus (e o scrape do
LiteLLM) quando o `litellm` reiniciava.

Solução: nenhum container fala com outro pelo IP interno. Todo tráfego vai pelo
**gateway da rede (`192.168.65.1`) + a porta publicada no host** do destino. O
gateway é fixo (identidade da rede, não muda em restart). O `start.sh` deriva o
gateway (`container network inspect litellm | jq -r .ipv4Gateway`) e injeta o
placeholder `__GW__` em todos os `.tpl` e envs.

Portas publicadas extras só por causa disso: Postgres `5433:5432` (o host:5432 já
é de outro projeto) e Tempo `4327:4317` (o host:4317 já é do OTel Collector).

Rotas atuais (todas via `192.168.65.1`):

| Origem → destino          | porta | prova (`test.sh`)     |
|---------------------------|-------|-----------------------|
| prometheus → litellm      | 4000  | target `up`           |
| litellm → postgres        | 5433  | `db: connected`       |
| litellm → otel            | 4318  | span exportado        |
| otel → tempo              | 4327  | span recebido         |
| grafana → tempo/prometheus| 3200/9090 | datasource ok     |
