#!/usr/bin/env bash
# Smoke test da stack: valida cada hop da rede (todos via gateway) + health.
# Não altera nada. Sai com código != 0 se algum check falhar.
set -uo pipefail
cd "$(dirname "$0")"

[ -f .env ] && source .env
GW=$(container network inspect litellm 2>/dev/null | jq -r '.[0].status.ipv4Gateway' || echo 192.168.65.1)

fail=0
ok()   { printf '  \033[32mOK\033[0m   %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }

echo ">> gateway: $GW"

echo "[1] litellm liveliness (host)"
[ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:4000/health/liveliness)" = "200" ] \
  && ok "GET :4000/health/liveliness = 200" || bad "litellm não responde em :4000"

echo "[2] litellm -> postgres (readiness testa o banco)"
r=$(curl -s http://localhost:4000/health/readiness)
echo "$r" | grep -q '"db":"connected"' && ok "db: connected" || bad "readiness: $r"

echo "[3] prometheus -> litellm (scrape)"
h=$(curl -s 'http://localhost:9090/api/v1/targets' | jq -r '.data.activeTargets[]|select(.labels.job=="litellm").health' 2>/dev/null)
[ "$h" = "up" ] && ok "target litellm = up" || bad "scrape do litellm: ${h:-sem target}"

echo "[4] otel -> tempo (spans ingeridos)"
n=$(curl -s http://localhost:3200/metrics | awk '/^tempo_distributor_spans_received_total/{print $2}')
[ -n "${n:-}" ] && ok "tempo recebeu ${n} spans" || bad "tempo sem métrica de spans (ainda subindo?)"

echo "[5] grafana up"
[ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:3000/api/health)" = "200" ] \
  && ok "grafana :3000 = 200" || bad "grafana não responde"

echo
[ "$fail" = "0" ] && echo ">> TODOS OS CHECKS PASSARAM" || echo ">> ALGUM CHECK FALHOU"
exit $fail
