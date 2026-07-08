receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
      http:
        endpoint: 0.0.0.0:4318

processors:
  batch: {}

exporters:
  # Espelha os spans no stdout do collector (`container logs litellm-otel`).
  debug:
    verbosity: normal
  # Encaminha para o Grafana Tempo (backend de armazenamento/consulta).
  otlp/tempo:
    endpoint: __GW__:4327
    tls:
      insecure: true

service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [batch]
      exporters: [debug, otlp/tempo]
  telemetry:
    logs:
      level: info
