#!/usr/bin/env bash
# Smoke test do gateway LiteLLM + observabilidade (sem DB).
#
# Estado operacional atual (2026-07-14):
#   - Gateway:        sempre saudável (testado abaixo).
#   - minimax/m3:     único modelo com inferência end-to-end OK.
#   - claude/*:       429 rate-limit do Anthropic na assinatura compartilhada.
#   - codex/*:        429 rate-limit do backend Responses.
#   - antigravity/*:  respostas truncadas por quota.
#
# Stack de observabilidade: litellm → Prometheus (métricas) + Tempo (traces).
# Grafana é a UI dos dois.
#
# Quando um sidecar voltar a responder de verdade, reative o teste do
# respectivo modelo abaixo. Não altera nada; sai com código != 0 se
# algum check falhar.
set -uo pipefail
cd "$(dirname "$0")"

[ -f .env ] && source .env

# Tokens de teste cadastrados em config/config.yaml > auth.tokens.
# (Mantidos aqui para referência; a fonte da verdade é o config.)
# Os checks [7][8][9] só rodam se esses tokens existirem no config.
ALICE_KEY="sk-alice-test-001"   # allowlist: minimax/*
BOB_KEY="sk-bob-test-002"       # allowlist: minimax/* + claude/*
# Token de produção dedicado ao projeto ../bartender: minimax/* + todos os MCPs.
BARTENDER_KEY=$(python3 -c "
import yaml
cfg = yaml.safe_load(open('config/config.yaml')) or {}
tokens = ((cfg.get('auth') or {}).get('tokens') or {})
for k, v in tokens.items():
    if v.get('user_id') == 'bartender':
        print(k); break
" 2>/dev/null || echo "")

# Verifica se os tokens de teste existem em config/config.yaml.
ALICE_PRESENT=$(python3 -c "
import yaml
cfg = yaml.safe_load(open('config/config.yaml')) or {}
tokens = ((cfg.get('auth') or {}).get('tokens') or {})
print('1' if '$ALICE_KEY' in tokens else '0')
" 2>/dev/null || echo 0)
BOB_PRESENT=$(python3 -c "
import yaml
cfg = yaml.safe_load(open('config/config.yaml')) or {}
tokens = ((cfg.get('auth') or {}).get('tokens') or {})
print('1' if '$BOB_KEY' in tokens else '0')
" 2>/dev/null || echo 0)
BARTENDER_PRESENT=$([ -n "$BARTENDER_KEY" ] && echo 1 || echo 0)

fail=0
ok()   { printf '  \033[32mOK\033[0m   %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }

chat_call() {
  local key="$1" model="$2"
  curl -sS -m 30 -X POST http://localhost:4000/v1/chat/completions \
    -H "Authorization: Bearer $key" \
    -H "Content-Type: application/json" \
    -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}],\"max_tokens\":8,\"stream\":false}"
}

chat_status() {
  # Imprime "HTTP_CODE BODY_KIND"
  chat_call "$1" "$2" \
    | python3 -c "
import sys, json
raw = sys.stdin.read()
try:
    r = json.loads(raw)
    kind = ('finish=' + r['choices'][0].get('finish_reason')) if 'choices' in r else ('error_code=' + str(r.get('error',{}).get('code')))
except Exception:
    kind = 'parse-fail'
print(kind)"
}

echo "[0] DNS entre containers (litellm resolve claude-proxy.internal)"
ip=$(container exec litellm python3 -c "import socket; print(socket.gethostbyname('claude-proxy.internal'))" 2>/dev/null)
[ -n "${ip:-}" ] && ok "claude-proxy.internal -> $ip" || bad "DNS .internal não resolve dentro do container"

echo "[1] litellm liveliness (host)"
[ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:4000/health/liveliness)" = "200" ] \
  && ok "GET :4000/health/liveliness = 200" || bad "litellm não responde em :4000"

echo "[2] litellm readiness (sem DB: 200 direto)"
r=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:4000/health/readiness)
case "$r" in
  200) ok "GET :4000/health/readiness = 200" ;;
  *)   bad "readiness: HTTP $r" ;;
esac

echo "[3] /v1/models expõe a model_list"
n=$(curl -s -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-}" http://localhost:4000/v1/models \
    | python3 -c "import sys,json; print(len(json.load(sys.stdin).get('data', [])))" 2>/dev/null)
[ "${n:-0}" -gt 0 ] && ok "/v1/models retornou $n modelos" \
  || bad "/v1/models vazio ou inacessível (Bearer LITELLM_MASTER_KEY)"

echo "[4] gateway MCP do litellm (rota /mcp existe)"
c=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:4000/mcp \
  -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-}" )
case "$c" in
  404|000) bad "rota /mcp não responde (HTTP $c)" ;;
  *)       ok  "GET :4000/mcp = $c (rota ativa)" ;;
esac

echo "[5] minimax/m3 — único modelo com inferência end-to-end OK"
status_code=$(curl -sS -m 30 -o /tmp/_litellm_t5.json -w '%{http_code}' -X POST http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-}" \
  -H "Content-Type: application/json" \
  -d '{"model":"minimax/m3","messages":[{"role":"user","content":"ping"}],"max_tokens":8,"stream":false}')
finish=$(python3 -c "
import json
try:
    r = json.load(open('/tmp/_litellm_t5.json'))
    print((r.get('choices') or [{}])[0].get('finish_reason') or r.get('error',{}).get('code') or '?')
except Exception: print('non-json')")
[ "$status_code" = "200" ] && case "$finish" in
  stop|length) ok "minimax/m3 finish_reason=$finish (respondeu)" ;;
  *)          bad "minimax/m3 respondeu mas finish=$finish" ;;
esac || bad "minimax/m3 falhou: HTTP $status_code"

echo "[6] custom_auth — chave inexistente retorna 401"
code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' -X POST http://localhost:4000/v1/chat/completions \
  -H "Authorization: Bearer sk-nao-existe-xyz" \
  -H "Content-Type: application/json" \
  -d '{"model":"minimax/m3","messages":[{"role":"user","content":"x"}],"max_tokens":4}')
[ "$code" = "401" ] && ok "sk-nao-existe-xyz → 401 (custom_auth rejeitou)" \
  || bad "sk-nao-existe-xyz deveria dar 401, deu $code"

echo "[7] custom_auth — Alice (allowlist minimax/*) com modelo permitido"
if [ "$ALICE_PRESENT" != "1" ]; then
  echo "  SKIP token $ALICE_KEY não cadastrado em config.yaml > auth.tokens"
else
  status=$(chat_status "$ALICE_KEY" "minimax/m3")
  case "$status" in
    finish=stop|finish=length) ok "Alice + minimax/m3 → $status" ;;
    *)                         bad "Alice + minimax/m3 deveria funcionar, deu: $status" ;;
  esac
fi

echo "[8] custom_auth — Alice com claude é BLOQUEADA pela allowlist"
if [ "$ALICE_PRESENT" != "1" ]; then
  echo "  SKIP token $ALICE_KEY não cadastrado em config.yaml > auth.tokens"
else
  code=$(curl -sS -m 10 -o /tmp/_litellm_t8.json -w '%{http_code}' -X POST http://localhost:4000/v1/chat/completions \
    -H "Authorization: Bearer $ALICE_KEY" \
    -H "Content-Type: application/json" \
    -d '{"model":"claude/haiku-4-5","messages":[{"role":"user","content":"x"}],"max_tokens":4}')
  err_msg=$(python3 -c "
import json
try:
    r = json.load(open('/tmp/_litellm_t8.json'))
    print(r.get('error',{}).get('message','')[:80])
except: print('')")
  [ "$code" = "401" ] && echo "$err_msg" | grep -q "not allowed" \
    && ok "Alice + claude/haiku-4-5 → 401 (allowlist bloqueou: $err_msg)" \
    || bad "Alice + claude/haiku-4-5 deveria dar 401 com msg 'not allowed', deu $code: $err_msg"
fi

echo "[9] custom_auth — Bob (allowlist minimax + claude) com codex é BLOQUEADO"
if [ "$BOB_PRESENT" != "1" ]; then
  echo "  SKIP token $BOB_KEY não cadastrado em config.yaml > auth.tokens"
else
  code=$(curl -sS -m 10 -o /tmp/_litellm_t9.json -w '%{http_code}' -X POST http://localhost:4000/v1/chat/completions \
    -H "Authorization: Bearer $BOB_KEY" \
    -H "Content-Type: application/json" \
    -d '{"model":"codex/gpt-5.4","messages":[{"role":"user","content":"x"}],"max_tokens":4}')
  [ "$code" = "401" ] && ok "Bob + codex/gpt-5.4 → 401 (allowlist bloqueou)" \
    || bad "Bob + codex/gpt-5.4 deveria dar 401, deu $code"
fi

echo "[10] custom_auth — bartender (projeto ../bartender): minimax + MCPs"
if [ "$BARTENDER_PRESENT" != "1" ] || [ -z "$BARTENDER_KEY" ]; then
  echo "  SKIP nenhum token com user_id=bartender em config.yaml > auth.tokens"
else
  # 10a. minimax/m3 funciona (allowed)
  status=$(chat_status "$BARTENDER_KEY" "minimax/m3")
  case "$status" in
    finish=stop|finish=length) ok "bartender + minimax/m3 → $status" ;;
    *)                         bad "bartender + minimax/m3 deveria funcionar: $status" ;;
  esac
  # 10b. claude é bloqueado pela allowlist
  code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' -X POST http://localhost:4000/v1/chat/completions \
    -H "Authorization: Bearer $BARTENDER_KEY" \
    -H "Content-Type: application/json" \
    -d '{"model":"claude/haiku-4-5","messages":[{"role":"user","content":"x"}],"max_tokens":4}')
  [ "$code" = "401" ] && ok "bartender + claude/haiku-4-5 → 401 (allowlist bloqueou)" \
    || bad "bartender + claude/haiku-4-5 deveria dar 401, deu $code"
  # 10c. MCP yooga permitido
  code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' -X POST "http://localhost:4000/mcp/?server=yooga" \
    -H "Authorization: Bearer $BARTENDER_KEY" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}')
  [ "$code" = "200" ] && ok "bartender + /mcp/?server=yooga → 200 (MCP permitido)" \
    || bad "bartender + /mcp yooga deveria dar 200, deu $code"
  # 10d. MCP google permitido
  code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' -X POST "http://localhost:4000/mcp/?server=google" \
    -H "Authorization: Bearer $BARTENDER_KEY" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}')
  [ "$code" = "200" ] && ok "bartender + /mcp/?server=google → 200 (MCP permitido)" \
    || bad "bartender + /mcp google deveria dar 200, deu $code"
  # 10e. MCP não permitido (server=foo) é bloqueado
  code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' -X POST "http://localhost:4000/mcp/?server=foo" \
    -H "Authorization: Bearer $BARTENDER_KEY" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}')
  [ "$code" = "401" ] && ok "bartender + /mcp/?server=foo → 401 (MCP allowlist bloqueou)" \
    || bad "bartender + /mcp foo deveria dar 401, deu $code"
fi

echo "[10b] custom_auth — pi (acesso total: 27 modelos + todos MCPs)"
PI_KEY=$(python3 -c "
import yaml
with open('$PWD/config/config.yaml') as f:
    for k,v in yaml.safe_load(f).get('auth',{}).get('tokens',{}).items():
        if v.get('user_id')=='pi': print(k); break")
if [ -z "${PI_KEY:-}" ]; then
  echo "  SKIP token sk-pi-* não cadastrado em config.yaml > auth.tokens"
else
  n_models=$(curl -s -H "Authorization: Bearer $PI_KEY" http://localhost:4000/v1/models \
    | python3 -c "import sys,json; print(len(json.load(sys.stdin)['data']))")
  [ "${n_models:-0}" = "27" ] && ok "pi + /v1/models → 27 modelos (acesso total)" \
    || bad "pi deveria ver 27 modelos, viu $n_models"
  code=$(curl -sS -m 30 -o /dev/null -w '%{http_code}' -X POST http://localhost:4000/v1/chat/completions \
    -H "Authorization: Bearer $PI_KEY" -H "Content-Type: application/json" \
    -d '{"model":"minimax/m3","messages":[{"role":"user","content":"oi"}],"max_tokens":8}')
  [ "$code" = "200" ] && ok "pi + minimax/m3 → 200" \
    || bad "pi + minimax/m3 deveria dar 200, deu $code"
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://localhost:4000/mcp/?server=yooga" \
    -H "Authorization: Bearer $PI_KEY" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}')
  [ "$code" = "200" ] && ok "pi + /mcp/?server=yooga → 200 (MCP permitido)" \
    || bad "pi + MCP yooga deveria dar 200, deu $code"
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://localhost:4000/mcp/?server=google" \
    -H "Authorization: Bearer $PI_KEY" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}')
  [ "$code" = "200" ] && ok "pi + /mcp/?server=google → 200 (MCP permitido)" \
    || bad "pi + MCP google deveria dar 200, deu $code"
fi

echo "[11] Prometheus — scrape do /metrics do litellm"
prom_health=$(curl -s 'http://localhost:9090/api/v1/targets' | python3 -c "
import sys, json
try:
    r = json.load(sys.stdin)
    for t in r['data']['activeTargets']:
        if t['labels'].get('job') == 'litellm':
            print(t['health']); break
except: print('parse-fail')")
[ "$prom_health" = "up" ] && ok "target litellm = up (Prometheus scrape OK)" \
  || bad "scrape do litellm: ${prom_health:-sem target}"

echo "[12] Prometheus — métricas de token emitidas pelo litellm"
# /metrics/ exige trailing slash; litellm emite séries com sufixo _metric_total.
n_metrics=$(curl -sL -H "Authorization: Bearer ${LITELLM_MASTER_KEY:-}" http://localhost:4000/metrics/ \
  | grep -cE '^litellm_(input_tokens|output_tokens|total_tokens|spend|requests)_metric_total')
[ "${n_metrics:-0}" -gt 0 ] && ok "litellm expõe $n_metrics séries de token/request/spend" \
  || bad "/metrics do litellm sem séries de token/request/spend"

echo "[13] Tempo — API, readiness e spans recebidos via OTLP"
code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:3200/status)
[ "$code" = "200" ] && ok "GET :3200/status = 200 (Tempo API up)" || bad "Tempo :3200/status → HTTP $code"
n_spans=$(curl -s http://localhost:3200/metrics | awk '/^tempo_distributor_spans_received_total{/{print $2; exit}')
[ -n "${n_spans:-}" ] && [ "${n_spans%.*}" -gt 0 ] 2>/dev/null \
  && ok "tempo recebeu ${n_spans} spans via OTLP do litellm" \
  || bad "tempo sem spans recebidos (call [5] deveria ter gerado)"

echo "[14] Grafana — health e dashboards LiteLLM provisionados"
[ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:3000/api/health)" = "200" ] \
  && ok "GET :3000/api/health = 200 (Grafana up)" || bad "Grafana não responde em :3000"
gauth="admin:${GRAFANA_ADMIN_PASSWORD:-admin}"
dash_tokens=$(curl -s -u "$gauth" \
  'http://localhost:3000/api/search?query=LiteLLM' | python3 -c "
import sys, json
try:
    r = json.load(sys.stdin)
    uids = [d.get('uid','') for d in r]
    print(' '.join(u for u in uids if 'token' in u or 'mcp' in u))
except: print('')")
echo "$dash_tokens" | grep -q 'litellm-tokens' \
  && ok "dashboard 'litellm-tokens' provisionado" \
  || bad "dashboard 'litellm-tokens' não encontrado"
echo "$dash_tokens" | grep -q 'litellm-mcp' \
  && ok "dashboard 'litellm-mcp' provisionado" \
  || bad "dashboard 'litellm-mcp' não encontrado"

echo
echo "(Outros modelos hoje retornam 429/403 por quota da assinatura;"
echo " reative os checks correspondentes em test.sh quando voltarem.)"
echo
[ "$fail" = "0" ] && echo ">> TODOS OS CHECKS PASSARAM" || echo ">> ALGUM CHECK FALHOU"
exit $fail