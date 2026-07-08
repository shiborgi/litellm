#!/usr/bin/env bash
# Para e remove os containers da stack (volumes de dados são preservados).
set -uo pipefail

for c in litellm-grafana litellm-prometheus litellm litellm-otel litellm-tempo litellm-postgres; do
  container stop "$c" 2>/dev/null && echo "parado: $c"
  container rm "$c" 2>/dev/null && echo "removido: $c"
done
