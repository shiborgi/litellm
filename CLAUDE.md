# CLAUDE.md — litellm

Leia [`README.md`](README.md) e a documentação canônica de
[operations](../docs/operations.md), [architecture](../docs/architecture.md),
[MCP](../docs/mcp-standard.md) e [proxies](../docs/proxy-standard.md).

## Guardrails locais

- Use Apple `container`, nunca Docker. `start.sh` é a autoridade do ciclo de
  vida dos 4 containers do projeto (`litellm`, `litellm-prometheus`,
  `litellm-tempo`, `litellm-grafana`).
- Stack: **4 containers, sem DB**. Sem Postgres; sem OTel collector
  intermediário (LiteLLM envia OTLP direto para o Tempo). Não reintroduza
  esses dois sem um plano próprio.
- Comunicação interna usa a rede `apps`, DNS `<container>.internal` e a
  porta interna. Nunca persista IP efêmero ou endereço de gateway.
- Isolamento opcional de agente: `NANOCLAW_AGENT_NETWORK=agents` (ou
  `AGENT_NETWORK`) dual-homa **apenas** o container `litellm` em `apps` +
  `agents`. Prometheus/Tempo/Grafana ficam em `apps` apenas.
- `start.sh` reusa containers existentes. Mudança em env, portas, mounts ou
  argumentos exige remover antes (`./stop.sh`).
- Segredos ficam em `.env`; `config/config.yaml` usa `os.environ/<VAR>`.
- Modo sem DB: `LITELLM_MASTER_KEY` (env) é admin; tokens adicionais vão
  em `config.yaml > auth.tokens`, validados por `config/auth.py` (custom
  auth registrado via `general_settings.custom_auth`). Regras:
  - Tokens retornam `user_role="proxy_admin"` para pular lookup de DB no
    LiteLLM; a checagem de allowlist é feita manualmente em
    `_enforce_request_restrictions` lendo o body.
  - `models` e `mcp_servers` em `auth.tokens[*]` aceitam wildcards (`*`).
  - Adicionar/remover token não exige restart (cache por mtime em auth.py).
  - Endpoints admin do LiteLLM (`/user/*`, `/key/*`) seguem exigindo DB.
- OTel: LiteLLM precisa de **ambos** `OTEL_EXPORTER=otlp_grpc` e
  `OTEL_ENDPOINT=http://litellm-tempo.internal:4317` no env para mandar
  traces; só `OTEL_EXPORTER_OTLP_ENDPOINT` não basta.
- Prometheus scrape precisa de Bearer com a master key no header
  `Authorization` (gera em `start.sh` via `sed` no template `.tpl`).
- Para Claude, preserve `anthropic/` e `api_base` **sem** `/v1`. Para
  Codex/Antigravity, preserve `hosted_vllm/` e `api_base` terminando
  em `/v1`, salvo mudança de protocolo deliberada e testada.
- Não encaminhe cabeçalhos do cliente indiscriminadamente para upstreams.
- Após mudança funcional ou de configuração, rode `./test.sh`; o script
  define os checks atuais (gateway + Prometheus + Tempo + Grafana), sem
  contagem fixa na documentação.