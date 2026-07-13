# Grafana Token/Cost Dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Provision a Grafana dashboard, grouped by provider (Claude / Codex /
OpenCode), showing token consumption and cost with fixed 5h/7d/30d rolling
windows plus a per-model breakdown, reusing the LiteLLM stack's existing
Prometheus + Grafana containers.

**Architecture:** Two static files dropped into the already-mounted
`config/grafana/provisioning/` tree (`dashboards.yaml` provider config +
`dashboards/json/litellm-tokens.json` dashboard definition). No changes to
`start.sh`, no new container, no port change — only `litellm-grafana` needs a
stop/start to pick up the new provisioning files.

**Tech Stack:** Grafana file-based dashboard provisioning, Prometheus/PromQL
(`litellm_total_tokens_metric_total`, `litellm_input_tokens_metric_total`,
`litellm_output_tokens_metric_total`, `litellm_spend_metric_total`), bash
(`test.sh`).

## Global Constraints

- Never use Docker — this project's runtime is Apple `container` only.
- Only touch `litellm` / `litellm-*` containers.
- No mount/env/port/argument change to any container — provisioning files
  live inside a directory that is already bind-mounted, so a plain
  `container stop litellm-grafana && container start litellm-grafana` is
  enough (no `delete`/recreate, no `start.sh` edit).
- `config/config.yaml`, `start.sh`, `test.sh` and other non-`.tpl` files in
  `config/` are edited directly (only `prometheus.yml.tpl` /
  `otel-collector.yaml.tpl`-style files are templated; the new dashboard
  files are plain static config, same category as the existing
  `config/grafana/provisioning/datasources/datasources.yaml`).
- After any functional/config change, run `./test.sh` and confirm all checks
  pass (script defines the current check count — do not hardcode "N/N" in
  docs).
- Prometheus datasource in this Grafana instance has `uid: prometheus` (see
  `config/grafana/provisioning/datasources/datasources.yaml:16-21`) — every
  panel/target in the dashboard JSON must reference
  `{"type": "prometheus", "uid": "prometheus"}`.

---

### Task 1: Provision the Grafana dashboard (provider config + dashboard JSON)

**Files:**
- Create: `config/grafana/provisioning/dashboards/dashboards.yaml`
- Create: `config/grafana/provisioning/dashboards/json/litellm-tokens.json`

**Interfaces:**
- Consumes: Prometheus datasource `uid: prometheus` (already provisioned in
  `config/grafana/provisioning/datasources/datasources.yaml`); metrics
  `litellm_total_tokens_metric_total`, `litellm_input_tokens_metric_total`,
  `litellm_output_tokens_metric_total`, `litellm_spend_metric_total`
  (labels include `model`, confirmed live via `curl -sL
  http://localhost:4000/metrics`).
- Produces: a dashboard reachable at Grafana `uid: litellm-tokens`, title
  `LiteLLM — tokens e custo por provider`, tag `litellm`. Task 2's test.sh
  check queries `GET /api/search?query=LiteLLM` and expects this dashboard
  in the results.

- [ ] **Step 1: Create the dashboard provider config**

Create `config/grafana/provisioning/dashboards/dashboards.yaml`:

```yaml
apiVersion: 1

providers:
  - name: litellm
    orgId: 1
    folder: ''
    type: file
    disableDeletion: false
    updateIntervalSeconds: 30
    allowUiUpdates: true
    options:
      path: /etc/grafana/provisioning/dashboards/json
```

- [ ] **Step 2: Create the dashboard JSON**

Create `config/grafana/provisioning/dashboards/json/litellm-tokens.json`
with this exact content (27 panels: 3 provider rows × [6 stat panels for
5h/7d/30d tokens+cost, 1 timeseries, 1 table]):

```json
{
  "uid": "litellm-tokens",
  "title": "LiteLLM — tokens e custo por provider",
  "tags": [
    "litellm"
  ],
  "timezone": "browser",
  "schemaVersion": 39,
  "version": 1,
  "refresh": "30s",
  "time": {
    "from": "now-6h",
    "to": "now"
  },
  "panels": [
    {
      "id": 1,
      "type": "row",
      "title": "Claude",
      "gridPos": { "h": 1, "w": 24, "x": 0, "y": 0 },
      "collapsed": false,
      "panels": []
    },
    {
      "id": 2,
      "type": "stat",
      "title": "Tokens (5h)",
      "gridPos": { "h": 4, "w": 4, "x": 0, "y": 1 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[5h]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 3,
      "type": "stat",
      "title": "Tokens (7d)",
      "gridPos": { "h": 4, "w": 4, "x": 4, "y": 1 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[7d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 4,
      "type": "stat",
      "title": "Tokens (30d)",
      "gridPos": { "h": 4, "w": 4, "x": 8, "y": 1 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[30d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 5,
      "type": "stat",
      "title": "Custo (5h)",
      "gridPos": { "h": 4, "w": 4, "x": 12, "y": 1 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[5h]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 6,
      "type": "stat",
      "title": "Custo (7d)",
      "gridPos": { "h": 4, "w": 4, "x": 16, "y": 1 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[7d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 7,
      "type": "stat",
      "title": "Custo (30d)",
      "gridPos": { "h": 4, "w": 4, "x": 20, "y": 1 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[30d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 8,
      "type": "timeseries",
      "title": "Claude — tokens ao longo do tempo",
      "gridPos": { "h": 8, "w": 24, "x": 0, "y": 5 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_total_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[$__rate_interval]))",
          "legendFormat": "{{model}}",
          "refId": "A"
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] }
    },
    {
      "id": 9,
      "type": "table",
      "title": "Claude — consumo por modelo",
      "gridPos": { "h": 8, "w": 24, "x": 0, "y": 13 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_input_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "A"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_output_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "B"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_total_tokens_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "C"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_spend_metric_total{model=~\"claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "D"
        }
      ],
      "transformations": [
        { "id": "merge", "options": {} },
        {
          "id": "organize",
          "options": {
            "renameByName": {
              "Value #A": "Input tokens",
              "Value #B": "Output tokens",
              "Value #C": "Total tokens",
              "Value #D": "Custo USD"
            },
            "excludeByName": { "Time": true }
          }
        }
      ],
      "fieldConfig": {
        "defaults": {},
        "overrides": [
          {
            "matcher": { "id": "byName", "options": "Custo USD" },
            "properties": [{ "id": "unit", "value": "currencyUSD" }]
          }
        ]
      }
    },
    {
      "id": 10,
      "type": "row",
      "title": "Codex",
      "gridPos": { "h": 1, "w": 24, "x": 0, "y": 21 },
      "collapsed": false,
      "panels": []
    },
    {
      "id": 11,
      "type": "stat",
      "title": "Tokens (5h)",
      "gridPos": { "h": 4, "w": 4, "x": 0, "y": 22 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[5h]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 12,
      "type": "stat",
      "title": "Tokens (7d)",
      "gridPos": { "h": 4, "w": 4, "x": 4, "y": 22 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[7d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 13,
      "type": "stat",
      "title": "Tokens (30d)",
      "gridPos": { "h": 4, "w": 4, "x": 8, "y": 22 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[30d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 14,
      "type": "stat",
      "title": "Custo (5h)",
      "gridPos": { "h": 4, "w": 4, "x": 12, "y": 22 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"gpt-5\\\\.[456].*\"}[5h]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 15,
      "type": "stat",
      "title": "Custo (7d)",
      "gridPos": { "h": 4, "w": 4, "x": 16, "y": 22 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"gpt-5\\\\.[456].*\"}[7d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 16,
      "type": "stat",
      "title": "Custo (30d)",
      "gridPos": { "h": 4, "w": 4, "x": 20, "y": 22 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"gpt-5\\\\.[456].*\"}[30d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 17,
      "type": "timeseries",
      "title": "Codex — tokens ao longo do tempo",
      "gridPos": { "h": 8, "w": 24, "x": 0, "y": 26 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_total_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[$__rate_interval]))",
          "legendFormat": "{{model}}",
          "refId": "A"
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] }
    },
    {
      "id": 18,
      "type": "table",
      "title": "Codex — consumo por modelo",
      "gridPos": { "h": 8, "w": 24, "x": 0, "y": 34 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_input_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "A"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_output_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "B"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_total_tokens_metric_total{model=~\"gpt-5\\\\.[456].*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "C"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_spend_metric_total{model=~\"gpt-5\\\\.[456].*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "D"
        }
      ],
      "transformations": [
        { "id": "merge", "options": {} },
        {
          "id": "organize",
          "options": {
            "renameByName": {
              "Value #A": "Input tokens",
              "Value #B": "Output tokens",
              "Value #C": "Total tokens",
              "Value #D": "Custo USD"
            },
            "excludeByName": { "Time": true }
          }
        }
      ],
      "fieldConfig": {
        "defaults": {},
        "overrides": [
          {
            "matcher": { "id": "byName", "options": "Custo USD" },
            "properties": [{ "id": "unit", "value": "currencyUSD" }]
          }
        ]
      }
    },
    {
      "id": 19,
      "type": "row",
      "title": "OpenCode",
      "gridPos": { "h": 1, "w": 24, "x": 0, "y": 42 },
      "collapsed": false,
      "panels": []
    },
    {
      "id": 20,
      "type": "stat",
      "title": "Tokens (5h)",
      "gridPos": { "h": 4, "w": 4, "x": 0, "y": 43 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[5h]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 21,
      "type": "stat",
      "title": "Tokens (7d)",
      "gridPos": { "h": 4, "w": 4, "x": 4, "y": 43 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[7d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 22,
      "type": "stat",
      "title": "Tokens (30d)",
      "gridPos": { "h": 4, "w": 4, "x": 8, "y": 43 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_total_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[30d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 23,
      "type": "stat",
      "title": "Custo (5h)",
      "gridPos": { "h": 4, "w": 4, "x": 12, "y": 43 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[5h]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 24,
      "type": "stat",
      "title": "Custo (7d)",
      "gridPos": { "h": 4, "w": 4, "x": 16, "y": 43 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[7d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 25,
      "type": "stat",
      "title": "Custo (30d)",
      "gridPos": { "h": 4, "w": 4, "x": 20, "y": 43 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum(increase(litellm_spend_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[30d]))",
          "refId": "A",
          "instant": true
        }
      ],
      "fieldConfig": { "defaults": { "unit": "currencyUSD" }, "overrides": [] },
      "options": {
        "reduceOptions": { "calcs": ["lastNotNull"], "fields": "", "values": false },
        "textMode": "auto",
        "colorMode": "value",
        "graphMode": "none"
      }
    },
    {
      "id": 26,
      "type": "timeseries",
      "title": "OpenCode — tokens ao longo do tempo",
      "gridPos": { "h": 8, "w": 24, "x": 0, "y": 47 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_total_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[$__rate_interval]))",
          "legendFormat": "{{model}}",
          "refId": "A"
        }
      ],
      "fieldConfig": { "defaults": { "unit": "short" }, "overrides": [] }
    },
    {
      "id": 27,
      "type": "table",
      "title": "OpenCode — consumo por modelo",
      "gridPos": { "h": 8, "w": 24, "x": 0, "y": 55 },
      "datasource": { "type": "prometheus", "uid": "prometheus" },
      "targets": [
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_input_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "A"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_output_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "B"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_total_tokens_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "C"
        },
        {
          "datasource": { "type": "prometheus", "uid": "prometheus" },
          "expr": "sum by (model) (increase(litellm_spend_metric_total{model=~\"glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*\"}[$__range]))",
          "format": "table",
          "instant": true,
          "refId": "D"
        }
      ],
      "transformations": [
        { "id": "merge", "options": {} },
        {
          "id": "organize",
          "options": {
            "renameByName": {
              "Value #A": "Input tokens",
              "Value #B": "Output tokens",
              "Value #C": "Total tokens",
              "Value #D": "Custo USD"
            },
            "excludeByName": { "Time": true }
          }
        }
      ],
      "fieldConfig": {
        "defaults": {},
        "overrides": [
          {
            "matcher": { "id": "byName", "options": "Custo USD" },
            "properties": [{ "id": "unit", "value": "currencyUSD" }]
          }
        ]
      }
    }
  ],
  "templating": {
    "list": []
  }
}
```

- [ ] **Step 3: Restart litellm-grafana to load the new provisioning files**

```bash
cd /Users/wada/Development/containers/litellm
container stop litellm-grafana
container start litellm-grafana
```

No `container delete` — the container's mount/env/args are unchanged, only
files inside the already-mounted host directory changed.

- [ ] **Step 4: Verify the dashboard is provisioned**

```bash
sleep 3
curl -s -u "admin:${GRAFANA_ADMIN_PASSWORD:-admin}" \
  'http://localhost:3000/api/search?query=LiteLLM' | python3 -m json.tool
```

Expected: a JSON array with one object where `"uid": "litellm-tokens"` and
`"title": "LiteLLM — tokens e custo por provider"`.

- [ ] **Step 5: Verify each provider's PromQL regex actually matches metrics**

```bash
cd /Users/wada/Development/containers/litellm
set -a; source .env; set +a
for regex in 'claude-(sonnet-5|opus-4-8|haiku-4-5|fable-5)$' 'gpt-5\\.[456].*' 'glm-.*|kimi-.*|deepseek-.*|mimo-.*|minimax-.*|qwen.*'; do
  echo "== $regex =="
  curl -s --data-urlencode "query=sum(increase(litellm_total_tokens_metric_total{model=~\"$regex\"}[7d]))" \
    'http://localhost:9090/api/v1/query' | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['status'], d['data']['result'])"
done
```

Expected: `status` is `success` for all three (an empty `result` list is
fine if that provider had no traffic in the last 7 days — it only means the
query is syntactically valid and the regex didn't error, not that traffic
is missing).

- [ ] **Step 6: Commit**

```bash
cd /Users/wada/Development/containers/litellm
git add config/grafana/provisioning/dashboards/
git commit -m "$(cat <<'EOF'
feat: provision Grafana dashboard for token/cost consumption by provider

Adds a file-provisioned dashboard grouping Claude/Codex/OpenCode traffic
via regex on the `model` label, with fixed 5h/7d/30d rolling-window stat
panels plus per-model timeseries and table breakdown per provider.
EOF
)"
```

---

### Task 2: Add dashboard-presence check to test.sh

**Files:**
- Modify: `test.sh:53-76` (insert a new check `[10]` between the existing
  `[9]` block and the final summary; renumber nothing else — `[9]` stays
  `[9]`, the new check is appended as `[10]`)

**Interfaces:**
- Consumes: `GET /api/search?query=LiteLLM` on `http://localhost:3000`
  (same Grafana API Task 1's Step 4 already validated manually), and
  `$GRAFANA_ADMIN_PASSWORD` from `.env` (already sourced at the top of
  `test.sh` via `[ -f .env ] && source .env`, same pattern used by
  `$LITELLM_MASTER_KEY` in checks `[6]`/`[9]`).
- Produces: nothing consumed by later tasks — this is the last check in the
  script.

- [ ] **Step 1: Add check [10] to test.sh**

Insert this block into `test.sh` right after the existing `[9]` block (after
the `bad "aliases ausentes: ${missing[*]}"` line) and before the trailing
`echo` / final summary lines:

```bash

echo "[10] grafana: dashboard LiteLLM provisionado"
dash=$(curl -s -u "admin:${GRAFANA_ADMIN_PASSWORD:-admin}" \
  'http://localhost:3000/api/search?query=LiteLLM' | jq -r '.[0].uid' 2>/dev/null)
[ "$dash" = "litellm-tokens" ] && ok "dashboard litellm-tokens encontrado" \
  || bad "dashboard litellm-tokens não encontrado (uid: ${dash:-vazio})"
```

- [ ] **Step 2: Run the full smoke test**

```bash
cd /Users/wada/Development/containers/litellm
./test.sh
```

Expected: `[10] grafana: dashboard LiteLLM provisionado` prints `OK
dashboard litellm-tokens encontrado`, and the script ends with `>> TODOS OS
CHECKS PASSARAM` (exit code 0). If any pre-existing check fails, that is a
pre-existing environment issue, not something this task introduced — do not
alter unrelated checks to force a pass.

- [ ] **Step 3: Commit**

```bash
cd /Users/wada/Development/containers/litellm
git add test.sh
git commit -m "$(cat <<'EOF'
test: add smoke check for the LiteLLM Grafana dashboard

Confirms the litellm-tokens dashboard is discoverable via Grafana's
search API after provisioning, matching the existing test.sh style of
one hop-check per stack dependency.
EOF
)"
```
