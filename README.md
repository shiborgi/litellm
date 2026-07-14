# LiteLLM no Apple `container`

Gateway de LLMs, MCPs e observabilidade no Apple `container`, sobre a rede
`apps` compartilhada. **Quatro containers** (`litellm` + Prometheus + Tempo
+ Grafana), sem banco de dados. Configuração em
[`config/config.yaml`](config/config.yaml) é a fonte única de verdade para
usuários, chaves, modelos e MCPs. Requisitos compartilhados, DNS, portas
publicadas e procedimentos operacionais em [`../docs/operations.md`](../docs/operations.md);
topologia em [`../docs/architecture.md`](../docs/architecture.md).

Opcionalmente o `litellm` pode ser dual-homed na rede `agents` para isolar
NanoClaw (ver [`docs/operations.md`](../docs/operations.md)). Os containers
de observabilidade ficam em `apps` apenas.

## Uso

```bash
cp .env.example .env   # preencha os segredos
./start.sh             # cria/reinicia os 4 containers
./stop.sh              # para e remove; volumes Prometheus/Tempo/Grafana preservados
./test.sh              # smoke test do gateway + observabilidade
```

`start.sh` é idempotente. Mudança em env, portas, mounts ou argumentos de
qualquer container exige removê-lo antes (`./stop.sh`).

Interfaces locais:

| Serviço | URL | Auth |
|---|---|---|
| LiteLLM API | `http://localhost:4000/v1` | Bearer `LITELLM_MASTER_KEY` |
| LiteLLM MCP | `http://localhost:4000/mcp` | Bearer `LITELLM_MASTER_KEY` |
| LiteLLM UI  | `http://localhost:4000/ui`  | `LITELLM_MASTER_KEY` |
| Prometheus  | `http://localhost:9090`      | sem auth (apps-only) |
| Tempo API   | `http://localhost:3200`      | sem auth (apps-only) |
| Grafana     | `http://localhost:3000`      | admin / `GRAFANA_ADMIN_PASSWORD` |

## Configuração: `config/config.yaml` + `config/auth.py`

Dois arquivos controlam o gateway, sem DB:

| Arquivo                  | O que controla                                 |
|--------------------------|------------------------------------------------|
| `config/config.yaml`     | `model_list`, `mcp_servers`, `auth.tokens`, `general_settings`, `litellm_settings.callbacks` |
| `config/auth.py`         | `custom_auth` que valida cada Bearer contra o `auth.tokens` |

### Usuários e chaves (sem DB)

`LITELLM_MASTER_KEY` (env) é admin — acesso total a todos os modelos e MCPs.
Tokens adicionais ficam em `config.yaml` > `auth.tokens`:

```yaml
auth:
  tokens:
    "sk-alice-xxx":
      user_id: alice
      models: ["minimax/*"]          # aliases permitidos; [] = todos
      mcp_servers: ["yooga"]         # MCPs permitidos; [] = todos
    "sk-bob-yyy":
      user_id: bob
      models: ["minimax/*", "claude/*"]
      mcp_servers: []
```

`config/auth.py` lê o YAML a cada request (cache por mtime — editar
tokens não exige restart). Wildcards são suportados (`*` casa qualquer
segmento). Para mover os tokens para um arquivo gitignored, defina
`LITELLM_AUTH_PATH=/caminho/secrets/auth.yaml` no `.env`.

O `user_id` de cada token aparece como **label `user=`** nas métricas do
Prometheus (`litellm_total_tokens_metric_total`, `litellm_spend_metric_total`),
segmentando gasto e latência por usuário no Grafana.

> **Limitação do modo sem DB**: como `auth.tokens` não passa por DB, não há
> rotação automática nem auditoria. Para rotação/auditoria, use a master key
> e rotacione manualmente em `config.yaml`. Para virtual keys por usuário
> persistentes e rotação, reative a imagem `litellm-database` + Postgres.

## Modelos e provedores

Lista efetiva em [`config/config.yaml`](config/config.yaml). Inclui:

- **Claude via assinatura:** nomes `claude/*`, provider `anthropic/`, e
  `api_base: http://claude-proxy.internal:3456` **sem** `/v1`. O provider
  anexa `/v1/messages`; o sidecar faz passthrough Anthropic.
- **Codex via assinatura ChatGPT:** nomes `codex/*`,
  provider `hosted_vllm/`, `api_base: http://codex-proxy.internal:8082/v1`.
  O sidecar expõe `/v1/chat/completions` traduzindo do Responses backend.
- **Antigravity (Gemini Cloud Code):** `antigravity/*`,
  `api_base: http://antigravity-proxy.internal:8083/v1`.
- **MiniMax:** `minimax/*`, `api_base: https://api.minimax.io/v1` (chave
  direta, sem proxy local).

Chaves de upstream vêm do `.env` (`os.environ/<VAR>`). Catálogo válido por
sidecar:

```bash
curl -H "Authorization: Bearer $CODEX_PROXY_API_KEY"        localhost:8082/v1/models
curl -H "Authorization: Bearer $ANTIGRAVITY_PROXY_API_KEY"  localhost:8083/v1/models
curl -H "x-api-key: $CLAUDE_PROXY_API_KEY"                  localhost:3456/v1/models
```

### Sidecars Claude/Codex/Antigravity

```bash
cd ../claude-proxy     && cp .env.example .env && npm ci && npm run auth && ./deploy.sh
cd ../codex-proxy      && cp .env.example .env && npm ci && npm run auth && ./deploy.sh
cd ../antigravity-proxy && cp .env.example .env && npm ci && npm run auth && ./deploy.sh
```

`CLAUDE_PROXY_API_KEY`, `CODEX_PROXY_API_KEY` e `ANTIGRAVITY_PROXY_API_KEY`
devem bater entre o `.env` do sidecar e do `litellm`.
Essas chaves protegem apenas a comunicação LiteLLM → sidecar; o OAuth das
assinaturas fica no sidecar e **não** deve ser enviado pelos clientes.
Detalhes em [`../claude-proxy/README.md`](../claude-proxy/README.md) e
equivalentes.

## MCP

Os servidores sob `mcp_servers` no `config.yaml` são Yooga e Google,
acessados pelo DNS interno:

- `http://yooga.internal:8080/mcp`;
- `http://google.internal:8081/mcp`.

Cada backend usa `auth_type: bearer_token` e sua própria variável de
ambiente. Permissão por token vem de `auth.tokens[*].mcp_servers`;
lista vazia significa todos os MCPs.

## Observabilidade

Quatro containers sobre `apps`, sem DB e sem OTel collector
intermediário — o LiteLLM envia OTLP direto para o Tempo.

```text
LiteLLM :4000/metrics  ────scrape────▶  Prometheus :9090
LiteLLM :4000 ────OTLP/gRPC (:4317)───▶  Tempo :3200
                                              ▲
                                              └── Grafana :3000 consulta ambos
```

- **LiteLLM expõe `/metrics/`** (autenticado com a master key) — formato
  Prometheus. Já vem segmentado por `user`, `model`, `key_alias`,
  `end_user`, `team`, `status_code`.
- **LiteLLM exporta traces via OTLP** direto para `litellm-tempo:4317`
  (env vars `OTEL_EXPORTER=otlp_grpc` + `OTEL_ENDPOINT`).
- **Prometheus** persiste métricas localmente (volume `litellm-promdata`).
- **Tempo** persiste traces localmente (volume `litellm-tempodata`,
  retenção 24h).
- **Grafana** provisiona dois datasources (Prometheus + Tempo) e o dashboard
  `litellm-tokens` (tokens e custo por provider). Volume `litellm-grafanadata`
  preserva dashboards editados pelo usuário.

Queries úteis (Prometheus):

```promql
# tokens (prompt + completion) por usuário e modelo, últimos 5m
sum by (user, model) (rate(litellm_input_tokens_metric_total[5m])
                    + rate(litellm_output_tokens_metric_total[5m]))

# requisições por status, últimos 5m
sum by (status_code) (rate(litellm_requests_metric_total[5m]))

# latência p95 por modelo, últimos 5m
histogram_quantile(0.95, sum by (le, model) (rate(litellm_request_total_latency_metric_bucket[5m])))
```

## Segredos e configuração

- `.env`: segredos, **nunca** versionado;
- `.env.example`: nomes das variáveis sem valores reais;
- `config/config.yaml`: models, MCPs, master key, tokens, callbacks;
- `config/auth.py`: lógica de validação dos tokens.

Quando adicionar um provider, exporte a variável em `.env` e referencie
com `os.environ/<VAR>` no `config.yaml`.