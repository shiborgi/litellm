#!/usr/bin/env bash
# Smoke test da stack: valida cada hop da rede (via DNS *.internal) + health.
# Não altera nada. Sai com código != 0 se algum check falhar.
set -uo pipefail
cd "$(dirname "$0")"

[ -f .env ] && source .env

fail=0
ok()   { printf '  \033[32mOK\033[0m   %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }

echo "[0] DNS entre containers (litellm resolve litellm-postgres.internal)"
ip=$(container exec litellm python3 -c "import socket; print(socket.gethostbyname('litellm-postgres.internal'))" 2>/dev/null)
[ -n "${ip:-}" ] && ok "litellm-postgres.internal -> $ip" || bad "DNS .internal não resolve dentro do container"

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

echo "[6] gateway MCP do litellm (rota /mcp existe)"
c=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:4000/mcp \
  -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-}" )
case "$c" in
  404|000) bad "rota /mcp não responde (HTTP $c)" ;;
  *)       ok  "GET :4000/mcp = $c (rota ativa)" ;;
esac

echo "[7] litellm -> claude-proxy (DNS + health)"
cp_health=$(container exec litellm python3 -c "import urllib.request; print(urllib.request.urlopen('http://claude-proxy.internal:3456/healthz', timeout=3).status)" 2>/dev/null)
[ "$cp_health" = "200" ] && ok "claude-proxy.internal:3456/healthz = 200" || bad "sidecar Claude indisponível"

echo "[8] litellm -> codex-proxy (DNS + health)"
cx_health=$(container exec litellm python3 -c "import urllib.request; print(urllib.request.urlopen('http://codex-proxy.internal:8082/healthz', timeout=3).status)" 2>/dev/null)
[ "$cx_health" = "200" ] && ok "codex-proxy.internal:8082/healthz = 200" || bad "sidecar Codex indisponível"

echo "[9] aliases para model discovery do Claude Code"
models=$(curl -s 'http://localhost:4000/v1/models?limit=1000' \
  -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-}" | jq -r '.data[]?.id' 2>/dev/null)
missing=()
for alias in \
  claude/glm-5.2 \
  claude/kimi-k2.7-code \
  claude/deepseek-v4-pro \
  claude/deepseek-v4-flash \
  claude/mimo-v2.5-pro \
  claude/minimax-m3 \
  claude/qwen3.7-max \
  claude/gpt-5.6-sol \
  claude/gpt-5.6-terra \
  claude/gpt-5.6-luna \
  claude/gpt-5.5 \
  claude/gpt-5.4 \
  claude/gpt-5.4-mini; do
  grep -Fxq "$alias" <<< "$models" || missing+=("$alias")
done
[ "${#missing[@]}" -eq 0 ] && ok "13 aliases claude/* publicados" \
  || bad "aliases ausentes: ${missing[*]}"

echo "[10] grafana: dashboard LiteLLM provisionado"
dash=$(curl -s -u "admin:${GRAFANA_ADMIN_PASSWORD:-admin}" \
  'http://localhost:3000/api/search?query=LiteLLM' | jq -r '.[0].uid' 2>/dev/null)
[ "$dash" = "litellm-tokens" ] && ok "dashboard litellm-tokens encontrado" \
  || bad "dashboard litellm-tokens não encontrado (uid: ${dash:-vazio})"

echo
[ "$fail" = "0" ] && echo ">> TODOS OS CHECKS PASSARAM" || echo ">> ALGUM CHECK FALHOU"
exit $fail
