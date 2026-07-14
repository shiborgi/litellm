#!/usr/bin/env bash
# Para e remove os containers da stack LiteLLM + observabilidade.
# Volumes de dados são preservados (prometheus, tempo, grafana).
set -uo pipefail

for c in litellm-grafana litellm-prometheus litellm-tempo litellm; do
  container stop "$c" 2>/dev/null && echo "parado: $c"
  container rm "$c" 2>/dev/null && echo "removido: $c"
done