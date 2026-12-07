# Lens: application and server metrics — RED / USE

Runtime-agnostic. Runtime-specific metric names are listed as examples; add your runtime's names here when you add
its lenses.

## Method

- **RED** per service/endpoint: **R**ate (req/s), **E**rrors (rate and %, by status/exception), **D**uration
  (p50/p95/p99 when available; many exporters only give an average).
- **USE** per resource (CPU, memory, GC, threads/workers, connection pools, queues, disk, network): **U**tilization,
  **S**aturation (queue, wait, throttling), **E**rrors.
- Always the incident window against a **baseline** (same weekday and hour, or before the change), on the same panel
  and with the same step. Mark deploys, changes and restarts.

## Operating (Grafana/Prometheus or exports)

1. Discover before assuming: the service's dashboards and datasources (`references/grafana.md`); metric names from
   the datasource's metric listing. Prefer existing curated dashboards.
2. Query with explicit `from/to` and a consistent step; **record each query (expression + window)** in the report.
3. Typical names (they vary by exporter):
   - JVM, Micrometer/Spring: `http_server_requests_seconds_*`, `hikaricp_connections_{active,pending,timeout_total}`,
     `jvm_memory_used_bytes`, `jvm_gc_pause_seconds_*`, `jvm_threads_*`, `process_cpu_usage`, `executor_*`.
   - JVM, traditional WebSphere (PMI): `was_*` — `references/websphere.md`.
   - JVM, JBoss EAP/WildFly: `base_*` (MicroProfile) and `jboss_*` — `references/jboss.md`; JMX exporter: `jmx_*`.
   - Containers: `container_cpu_usage_seconds_total`, `container_cpu_cfs_throttled_*`, `container_memory_working_set_bytes`.
   - OpenTelemetry semantic conventions: `http.server.request.duration`, `db.client.connection.*`, `process.*`.
4. For analysis outside Grafana, download series as CSV with `scripts/prometheus-csv.sh` (format `time,series,value`).

## Reading

- **Leading indicator**: which metric changed **first**? Pool wait before latency → database/pool; GC pause before
  latency → memory. Precedence is a clue, not proof (`lenses/causality.md`).
- Threads waiting for a connection → pool exhausted. Before growing the pool, check whether the connection **hold
  time** went up: if it did and the database is idle, the application holds the connection while doing something
  else (CPU, internal lock, external call). A bigger pool does not fix that.
- Connection waits = 0 and high hold time → same conclusion.
- Queue consumer time rising on every server for the same destination → slow external destination.
- One server with twice the time of the others, with the same volume → local cause.
- Low CPU right after a restart is not an improvement: wait for it to stabilize and compare with the same hour of
  the previous day.

## Pitfalls

Averages hide tails; long steps hide peaks; 5-minute averages over the whole cluster hide relationships (use per
server and per minute); dashboards may filter instances; clocks differ between sources; counters reset on restart
(use `rate()`/`increase()`).
