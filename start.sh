#!/usr/bin/env bash
# Sobe a stack LiteLLM + observabilidade no Apple Containers.
# Stack: litellm + prometheus + tempo + grafana (4 containers).
# Sem Postgres; sem OTel collector intermediário (LiteLLM manda OTLP direto
# para o Tempo). Configuração em config/config.yaml + config/auth.py é a
# fonte única para models, MCPs, master key, admin users, tokens e callbacks.
set -euo pipefail
cd "$(dirname "$0")"

source .env

# Rede compartilhada por todos os projetos (litellm, yooga, proxies).
NETWORK=apps
# Rede opcional para isolamento de agentes NanoClaw (hostOnly / internal).
# Quando setada, apenas o container `litellm` é dual-homed: agent net
# (único par para containers de agente) + apps (proxies, MCPs, Prometheus,
# Tempo, Grafana).
AGENT_NETWORK="${NANOCLAW_AGENT_NETWORK:-${AGENT_NETWORK:-}}"
# Domínio DNS local (sudo container system dns create internal). Com
# [dns] domain = "internal" no ~/.config/container/config.toml, cada container
# registra o hostname <nome>.internal no DNS da vmnet — containers se falam
# por nome, sem IP hardcoded e sem depender do gateway.
DNS_DOMAIN=internal

if ! container system dns list | grep -qw "$DNS_DOMAIN"; then
  echo "ERRO: domínio DNS '$DNS_DOMAIN' não existe." >&2
  echo "Rode: sudo container system dns create $DNS_DOMAIN" >&2
  exit 1
fi

container network create "$NETWORK" 2>/dev/null || true

# Garante que um container existente (parado após container system stop/start)
# seja religado. Sem isso, o bloco seguinte pula a criação e o resto quebra
# tentando DNS/exec num container inativo.
ensure_running() {
  local name="$1"
  if container inspect "$name" >/dev/null 2>&1; then
    container start "$name" >/dev/null 2>&1 || true
    return 0
  fi
  return 1
}

# --- Grafana Tempo (storage de traces; recebe OTLP direto do LiteLLM) ---
if ! ensure_running litellm-tempo; then
  echo ">> Iniciando tempo..."
  # Volume ext4 nasce root; a imagem do tempo roda como uid 10001.
  container run --rm --entrypoint /bin/sh -u root \
    -v litellm-tempodata:/var/tempo \
    docker.io/grafana/tempo:2.6.1 -c "chown -R 10001:10001 /var/tempo" 2>/dev/null || true
  container run -d --name litellm-tempo --network "$NETWORK" \
    -p 3200:3200 \
    -v "$PWD/config/tempo.yaml:/etc/tempo.yaml" \
    -v litellm-tempodata:/var/tempo \
    docker.io/grafana/tempo:2.6.1 \
    -config.file=/etc/tempo.yaml
fi
echo ">> tempo em litellm-tempo.$DNS_DOMAIN (OTLP grpc:4317 / http:4318 → query http:3200)"

# --- LiteLLM ---
# Dual-home sobre AGENT_NETWORK quando pedido (isolamento NanoClaw).
# Apple Container não tem `network connect` — se litellm existe só em apps,
# recria com as duas redes.
litellm_needs_recreate=0
if container inspect litellm >/dev/null 2>&1 && [[ -n "$AGENT_NETWORK" ]]; then
  if ! container inspect litellm | grep -q "\"network\" *: *\"$AGENT_NETWORK\""; then
    litellm_needs_recreate=1
  fi
fi
if [[ "$litellm_needs_recreate" -eq 1 ]]; then
  echo ">> Recriando litellm dual-homed ($AGENT_NETWORK + $NETWORK)..."
  container stop litellm >/dev/null 2>&1 || true
  container rm litellm >/dev/null 2>&1 || true
fi
if [[ -n "$AGENT_NETWORK" ]]; then
  container network create --internal "$AGENT_NETWORK" 2>/dev/null || true
fi
if ! ensure_running litellm; then
  echo ">> Iniciando litellm..."
  # apps PRIMEIRO para que o DNS resolva os pares *.internal (proxies, MCPs,
  # Tempo). agents depois (hostOnly / internal) — containers de agente chegam
  # por IP.
  net_args=(--network "$NETWORK")
  if [[ -n "$AGENT_NETWORK" ]]; then
    net_args=(--network "$NETWORK" --network "$AGENT_NETWORK")
    echo ">> redes: $NETWORK (services/DNS) + $AGENT_NETWORK (agent)"
  fi
  container run -d --name litellm "${net_args[@]}" \
    --memory 2g \
    -p 4000:4000 \
    -e LITELLM_MASTER_KEY="$LITELLM_MASTER_KEY" \
    -e CLAUDE_PROXY_API_KEY="${CLAUDE_PROXY_API_KEY:-}" \
    -e CODEX_PROXY_API_KEY="${CODEX_PROXY_API_KEY:-}" \
    -e ANTIGRAVITY_PROXY_API_KEY="${ANTIGRAVITY_PROXY_API_KEY:-}" \
    -e MINIMAX_API_KEY="${MINIMAX_API_KEY:-}" \
    -e YOOGA_MCP_TOKEN="${YOOGA_MCP_TOKEN:-}" \
    -e GOOGLE_MCP_TOKEN="${GOOGLE_MCP_TOKEN:-}" \
    -e SERVER_ROOT_PATH="/litellm" \
    -e LITELLM_CUSTOM_AUTH=/app/auth.py \
    -e LITELLM_AUTH_PATH=/app/secrets/auth.yaml \
    -e OTEL_EXPORTER="otlp_grpc" \
    -e OTEL_ENDPOINT="http://litellm-tempo.$DNS_DOMAIN:4317" \
    -e OTEL_EXPORTER_OTLP_ENDPOINT="http://litellm-tempo.$DNS_DOMAIN:4317" \
    -v "$PWD/config/config.yaml:/app/config.yaml" \
    -v "$PWD/config/auth.py:/app/auth.py" \
    -v "$PWD/config/secrets:/app/secrets:ro" \
    ghcr.io/berriai/litellm:main-stable \
    --config /app/config.yaml --port 4000
fi
echo ">> litellm em litellm.$DNS_DOMAIN:4000 (host: http://localhost:4000)"
if [[ -n "$AGENT_NETWORK" ]]; then
  echo ">> litellm também em rede de agentes: $AGENT_NETWORK"
fi

# --- Prometheus ---
# Gera a config a partir do .tpl (injeta só o master key; alvo é DNS fixo).
sed -e "s/__LITELLM_MASTER_KEY__/$LITELLM_MASTER_KEY/" \
    -e "s/__GW__/litellm-tempo.$DNS_DOMAIN/" \
    config/grafana/provisioning/datasources/datasources.yaml.tpl \
    > config/grafana/provisioning/datasources/datasources.yaml
sed -e "s/__LITELLM_MASTER_KEY__/$LITELLM_MASTER_KEY/" \
    -e "s|__GW__|litellm.$DNS_DOMAIN|" \
    config/prometheus.yml.tpl > config/prometheus.yml

if ! ensure_running litellm-prometheus; then
  echo ">> Iniciando prometheus..."
  # Volume ext4 nasce com dono root; prometheus roda como nobody (65534).
  container run --rm --entrypoint /bin/sh -u root \
    -v litellm-promdata:/prometheus \
    docker.io/prom/prometheus:latest -c "chown -R nobody:nobody /prometheus"
  container run -d --name litellm-prometheus --network "$NETWORK" \
    -p 9090:9090 \
    -v "$PWD/config:/etc/prometheus/conf" \
    -v litellm-promdata:/prometheus \
    docker.io/prom/prometheus:latest \
    --config.file=/etc/prometheus/conf/prometheus.yml \
    --storage.tsdb.path=/prometheus
fi
echo ">> prometheus em litellm-prometheus.$DNS_DOMAIN:9090 (scrape de litellm:4000/metrics)"

# --- Grafana (UI única: Prometheus métricas + Tempo traces) ---
if ! ensure_running litellm-grafana; then
  echo ">> Iniciando grafana..."
  # Volume ext4 nasce root; a imagem do grafana roda como uid 472.
  container run --rm --entrypoint /bin/sh -u root \
    -v litellm-grafanadata:/var/lib/grafana \
    docker.io/grafana/grafana:11.3.0 -c "chown -R 472:472 /var/lib/grafana" 2>/dev/null || true
  container run -d --name litellm-grafana --network "$NETWORK" \
    -p 3000:3000 \
    -e GF_SECURITY_ADMIN_USER=admin \
    -e GF_SECURITY_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-admin}" \
    -v "$PWD/config/grafana/provisioning:/etc/grafana/provisioning" \
    -v litellm-grafanadata:/var/lib/grafana \
    docker.io/grafana/grafana:11.3.0
fi
echo ">> grafana em litellm-grafana.$DNS_DOMAIN:3000 (host: http://localhost:3000)"

echo
echo "Stack no ar:"
container ls | grep -E "^ID|litellm"
echo
echo "LiteLLM API:    http://localhost:4000/v1    (Bearer: LITELLM_MASTER_KEY)"
echo "LiteLLM MCP:    http://localhost:4000/mcp    (Bearer: LITELLM_MASTER_KEY)"
echo "LiteLLM UI:     http://localhost:4000/ui     (login: LITELLM_MASTER_KEY)"
echo "Prometheus:     http://localhost:9090        (scrape do /metrics do litellm)"
echo "Tempo API:      http://localhost:3200        (traces via OTLP: litellm → tempo:4317)"
echo "Grafana:        http://localhost:3000        (login: admin / GRAFANA_ADMIN_PASSWORD)"