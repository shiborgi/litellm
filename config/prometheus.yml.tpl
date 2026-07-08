global:
  scrape_interval: 15s
  evaluation_interval: 15s

scrape_configs:
  - job_name: litellm
    metrics_path: /metrics
    authorization:
      type: Bearer
      credentials: "__LITELLM_MASTER_KEY__"
    static_configs:
      - targets: ["__GW__:4000"]

  - job_name: prometheus
    static_configs:
      - targets: ["localhost:9090"]
