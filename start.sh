#!/usr/bin/env bash
# Sobe a stack LiteLLM (postgres + tempo + otel-collector + litellm + prometheus
# + grafana) no Apple Containers.
set -euo pipefail
cd "$(dirname "$0")"

source .env

NETWORK=litellm

get_ip() {
  container inspect "$1" | jq -r '.[0].status.networks[0].ipv4Address' | cut -d/ -f1
}

container network create "$NETWORK" 2>/dev/null || true

# Gateway da rede (IP FIXO da rede, não muda em restart de container). Todo tráfego
# entre containers passa por aqui + porta publicada no host — nada de IP de container
# hardcoded, que morre quando o container reinicia e pega IP novo.
GW=$(container network inspect "$NETWORK" | jq -r '.[0].status.ipv4Gateway')
echo ">> gateway da rede $NETWORK: $GW"
container volume create litellm-pgdata 2>/dev/null || true
container volume create litellm-promdata 2>/dev/null || true
container volume create litellm-tempodata 2>/dev/null || true
container volume create litellm-grafanadata 2>/dev/null || true

# --- PostgreSQL ---
if ! container inspect litellm-postgres >/dev/null 2>&1; then
  echo ">> Iniciando postgres..."
  container run -d --name litellm-postgres --network "$NETWORK" \
    -p 5433:5432 \
    -e POSTGRES_USER="$POSTGRES_USER" \
    -e POSTGRES_PASSWORD="$POSTGRES_PASSWORD" \
    -e POSTGRES_DB="$POSTGRES_DB" \
    -e PGDATA=/var/lib/postgresql/data/pgdata \
    -v litellm-pgdata:/var/lib/postgresql/data \
    docker.io/library/postgres:16-alpine
fi

echo ">> Aguardando postgres aceitar conexões..."
for i in $(seq 1 30); do
  if container exec litellm-postgres pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
container exec litellm-postgres pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"

PG_IP=$(get_ip litellm-postgres)
echo ">> postgres em $PG_IP"

# --- Grafana Tempo (backend de traces; antes do collector p/ termos o IP) ---
if ! container inspect litellm-tempo >/dev/null 2>&1; then
  echo ">> Iniciando tempo..."
  # volume ext4 nasce root; a imagem do tempo roda como uid 10001
  container run --rm --entrypoint /bin/sh -u root \
    -v litellm-tempodata:/var/tempo \
    docker.io/grafana/tempo:2.6.1 -c "chown -R 10001:10001 /var/tempo" 2>/dev/null || true
  container run -d --name litellm-tempo --network "$NETWORK" \
    -p 3200:3200 \
    -p 4327:4317 \
    -v "$PWD/config/tempo.yaml:/etc/tempo.yaml" \
    -v litellm-tempodata:/var/tempo \
    docker.io/grafana/tempo:2.6.1 \
    -config.file=/etc/tempo.yaml
fi

TEMPO_IP=$(get_ip litellm-tempo)
echo ">> tempo em $TEMPO_IP (query http:3200)"

# --- OpenTelemetry Collector (antes do litellm p/ termos o IP) ---
# Gera a config do collector: exporta traces pro Tempo via gateway:4327 (publicado).
sed "s/__GW__/$GW/" config/otel-collector.yaml.tpl > config/otel-collector.yaml

if ! container inspect litellm-otel >/dev/null 2>&1; then
  echo ">> Iniciando otel-collector..."
  container run -d --name litellm-otel --network "$NETWORK" \
    -p 4317:4317 -p 4318:4318 \
    -v "$PWD/config:/etc/otelcol" \
    docker.io/otel/opentelemetry-collector-contrib:latest \
    --config /etc/otelcol/otel-collector.yaml
fi

OTEL_IP=$(get_ip litellm-otel)
echo ">> otel-collector em $OTEL_IP (OTLP http:4318 / grpc:4317 -> tempo)"

# --- LiteLLM ---
if ! container inspect litellm >/dev/null 2>&1; then
  echo ">> Iniciando litellm..."
  container run -d --name litellm --network "$NETWORK" \
    --memory 4g \
    -p 4000:4000 \
    -e DATABASE_URL="postgresql://$POSTGRES_USER:$POSTGRES_PASSWORD@$GW:5433/$POSTGRES_DB" \
    -e LITELLM_MASTER_KEY="$LITELLM_MASTER_KEY" \
    -e LITELLM_SALT_KEY="$LITELLM_SALT_KEY" \
    -e OPENCODE_ZEN_API_KEY="${OPENCODE_ZEN_API_KEY:-}" \
    -e OTEL_EXPORTER="otlp_http" \
    -e OTEL_ENDPOINT="http://$GW:4318" \
    -v "$PWD/config:/app/custom" \
    ghcr.io/berriai/litellm-database:main-stable \
    --config /app/custom/config.yaml --port 4000
fi

LITELLM_IP=$(get_ip litellm)
echo ">> litellm em $LITELLM_IP (host: http://localhost:4000)"

# --- Prometheus ---
sed -e "s/__GW__/$GW/" \
    -e "s/__LITELLM_MASTER_KEY__/$LITELLM_MASTER_KEY/" \
    config/prometheus.yml.tpl > config/prometheus.yml

if container inspect litellm-prometheus >/dev/null 2>&1; then
  # config já montada via bind mount; recarrega para pegar IP novo do litellm
  container exec litellm-prometheus kill -HUP 1 2>/dev/null || true
fi

if ! container inspect litellm-prometheus >/dev/null 2>&1; then
  echo ">> Iniciando prometheus..."
  # volume ext4 nasce com dono root; prometheus roda como nobody (65534)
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

# --- Grafana (UI de métricas + traces; datasources Tempo e Prometheus) ---
PROM_IP=$(get_ip litellm-prometheus)
mkdir -p config/grafana/provisioning/datasources
sed -e "s/__GW__/$GW/g" \
    config/grafana/provisioning/datasources/datasources.yaml.tpl \
    > config/grafana/provisioning/datasources/datasources.yaml

if ! container inspect litellm-grafana >/dev/null 2>&1; then
  echo ">> Iniciando grafana..."
  # volume ext4 nasce root; a imagem do grafana roda como uid 472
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
echo ">> grafana em $(get_ip litellm-grafana) (host: http://localhost:3000)"

echo
echo "Stack no ar:"
container ls | grep -E "^ID|litellm"
echo
echo "LiteLLM UI:   http://localhost:4000/ui  (login: admin / LITELLM_MASTER_KEY do .env)"
echo "Prometheus:   http://localhost:9090"
echo "Tempo (API):  http://localhost:3200   (traces via OTLP: litellm -> otel-collector -> tempo)"
echo "Grafana:      http://localhost:3000   (login: admin / GRAFANA_ADMIN_PASSWORD do .env)"
