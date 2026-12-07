# Application server: JBoss EAP / WildFly (MicroProfile and WildFly metrics in Prometheus)

JBoss EAP 7.x/8 and WildFly publish their metrics on the management interface (`:9990/metrics`), usually scraped by
a ServiceMonitor on OpenShift/Kubernetes. Two families:

| Family | Prefix | What |
|---|---|---|
| MicroProfile base (JVM) | `base_*` | heap/non-heap (`base_memory_*`), GC per collector (`base_gc_total`, `base_gc_time_total_seconds`, label `name`), threads (`base_thread_count`, `base_thread_max_count`), CPU (`base_cpu_processCpuLoad`, `base_cpu_availableProcessors`), uptime |
| WildFly subsystems | `jboss_*` | datasource pools (`jboss_datasources_pool_*`, `jboss_datasources_jdbc_*`), HTTP (`jboss_undertow_*`), transactions (`jboss_transactions_*`), EE executors (`jboss_ee_*`), IO workers (`jboss_io_*`), EJB (`jboss_ejb3_*`), JCA, batch, messaging, Infinispan, JGroups |

On a container platform, the cAdvisor and kube-state-metrics series of the same pod complete the picture
(`container_*`, `kube_pod_container_resource_*`). Discover what exists before writing expressions:
`list label values __name__` with `{namespace="<ns>"}` (`references/grafana.md`).

**Statistics must be enabled** or the counters read zero: `statistics-enabled=true` on each datasource and on the
undertow subsystem (`/subsystem=undertow:write-attribute(name=statistics-enabled,value=true)`), and
`record-request-start-time=true` on the HTTP listener for `jboss_undertow_processing_time_*`.

## Labels

| Series | Labels that identify it |
|---|---|
| Datasource pools | `data_source` (non-XA) **or** `xa_data_source` (XA): aggregate by both, `max by (data_source, xa_data_source)` |
| HTTP | `deployment`, `subdeployment`, `servlet` (per servlet) **and** a separate series with `http_listener`, `server` (per listener) |
| Executors | `managed_executor_service`, `managed_scheduled_executor_service`; IO: `worker` |
| GC | `name` (`G1 Young Generation`, `G1 Old Generation`…) |
| Platform | `pod`, `container`, `namespace` (the pod name changes on every deploy) |

## Reference PromQL

`$N` is the selector of the application (e.g. `namespace="<ns>"` or `job="<app>"`); `$S` = `$N,servlet!=""`.

| Indicator | Expression |
|---|---|
| Requests/min | `sum by (pod) (rate(jboss_undertow_request_count_total{$S}[5m])) * 60` |
| Average time per request (ms) | `sum by (pod) (rate(jboss_undertow_total_request_time_total_seconds{$S}[5m])) / sum by (pod) (rate(jboss_undertow_request_count_total{$S}[5m])) * 1000` |
| Requests and time per application | the same with `by (deployment)` or `by (deployment, servlet)` |
| Errors/min (listener) | `sum by (pod) (rate(jboss_undertow_error_count_total{$N,http_listener!=""}[5m])) * 60` |
| Active HTTP sessions | `sum by (pod) (jboss_undertow_active_sessions{$N})` |
| Connections in use per pool | `max by (data_source, xa_data_source) (jboss_datasources_pool_in_use_count{$N})` |
| Pool headroom | `jboss_datasources_pool_available_count` (= max pool size − in use) |
| Peak in use since start | `jboss_datasources_pool_max_used_count` |
| Threads waiting for a connection | `jboss_datasources_pool_wait_count` (now); `jboss_datasources_pool_max_wait_count` (peak) |
| Total time getting connections (s/min) | `sum by (data_source, xa_data_source) (rate(jboss_datasources_pool_total_get_time{$N}[5m])) * 60 / 1000` |
| Total time holding connections (s/min) | `sum by (data_source, xa_data_source) (rate(jboss_datasources_pool_total_usage_time{$N}[5m])) * 60 / 1000` |
| Failed waits for a connection | `increase(jboss_datasources_pool_blocking_failure_count{$N}[1h])` |
| Prepared statement cache hit % | `jboss_datasources_jdbc_prepared_statement_cache_hit_count / jboss_datasources_jdbc_prepared_statement_cache_access_count * 100` |
| Committed transactions/min | `sum by (pod) (rate(jboss_transactions_number_of_committed_transactions_total{$N}[5m])) * 60` |
| Transaction timeouts and rollbacks | `increase(jboss_transactions_number_of_timed_out_transactions_total{$N}[1h])`, `..._system_rollbacks_total`, `..._application_rollbacks_total` |
| In-flight transactions | `jboss_transactions_number_of_inflight_transactions{$N}` |
| Hung threads (EE executors) | `jboss_ee_hung_thread_count{$N}` |
| Busy IO worker threads | `jboss_io_busy_task_thread_count{$N}` against `jboss_io_max_pool_size` |
| Heap used / max (MiB) | `base_memory_usedHeap_bytes{$N} / 1048576`, `base_memory_maxHeap_bytes{$N} / 1048576` |
| Non-heap used (MiB) | `base_memory_usedNonHeap_bytes{$N} / 1048576` |
| % of time in GC | `sum by (pod) (rate(base_gc_time_total_seconds{$N}[5m])) * 100` |
| Average GC pause (ms) | `sum by (pod, name) (rate(base_gc_time_total_seconds{$N}[5m])) / sum by (pod, name) (rate(base_gc_total{$N}[5m])) * 1000` |
| Threads | `base_thread_count{$N}`, peak `base_thread_max_count` |
| CPUs the JVM sees | `base_cpu_availableProcessors{$N}` |
| Container CPU (cores) | `sum by (pod) (rate(container_cpu_usage_seconds_total{$N,container="<c>"}[5m]))` |
| CPU throttling % | `rate(container_cpu_cfs_throttled_periods_total[5m]) / rate(container_cpu_cfs_periods_total[5m]) * 100` (only with a CPU limit) |
| Container memory vs limit | `container_memory_working_set_bytes{$N,container="<c>"} / container_spec_memory_limit_bytes{...}` |
| Requests and limits | `kube_pod_container_resource_requests{$N,container="<c>"}`, `kube_pod_container_resource_limits{...}` (query them separately: `or` drops one of the two) |
| OOM kills | `container_oom_events_total`, `kube_pod_container_status_last_terminated_reason{reason="OOMKilled"}` |
| Restarts / deploys | `base_jvm_uptime_seconds` (drop) and a new `pod` label |

For correlation and window comparison, download with `LABELS=pod scripts/prometheus-csv.sh` (per pod) or aggregate
with `sum(...)` and `LABELS=none` (whole application, survives deploys).

## Pitfalls

- **HTTP is counted twice**: `jboss_undertow_request_count_total` exists per servlet **and** per listener;
  `jboss_undertow_total_request_time_total_seconds` exists only per servlet. Summing every series doubles the
  request rate and halves the average time. Always filter `servlet!=""` (or only `http_listener!=""` for the
  listener totals and errors). A real case: 25 req/min per listener, 24 per servlet, 49 when summed.
- **`jboss_datasources_pool_timed_out` is not a wait timeout**: it counts connections closed by the idle timeout
  (it matches `destroyed_count`). Waits are `wait_count`/`max_wait_count`/`blocking_failure_count`.
- **`average_*` and `max_*` pool metrics are since start** (in milliseconds), not windowed: they barely move after a
  few hours and are reset by a restart. For a window, use `rate()` of the `total_*` counters.
- **XA and non-XA pools** have different labels; `sum by (data_source)` silently drops XA pools.
- **`availableProcessors` comes from the CPU request** when there is no CPU limit (container support): a request of
  0.75 core gives 1 CPU, so G1 runs one parallel GC thread and `ForkJoinPool`/IO sizing follow, even when the pod
  uses 2+ cores. Long young pauses with low CPU are the sign. Fix with `-XX:ActiveProcessorCount=<n>` or a larger
  request.
- **Container memory is heap + everything else**: metaspace (many deployments → large), code cache, thread stacks,
  direct buffers, GC structures. Compare `container_memory_working_set_bytes` with the limit, not the heap with
  `-Xmx`; 1.5 GiB of non-heap with 100 deployments is normal. The kernel OOM kill (`OOMKilled`, exit 137) leaves no
  Java heap dump.
- **The pod name changes on every deploy** (and two pods overlap during a rolling update): per-pod series are short;
  sum per application for 24 h views and mark the deploys.
- **`base_thread_max_count` is the peak since start**: startup (deploying many EARs) often sets it.
- **Management interface**: metrics, CLI and JMX share port 9990; on OpenShift it is usually reachable only inside
  the pod or through the ServiceMonitor.

## Reading

- Requests/min ↑ and DB statements ↑ together (high Spearman, application first in Granger) → the application is the
  database's load; look for the endpoint (`by (deployment, servlet)`).
- Average time ↑ with volume flat → heavy requests or a dependency, not saturation; check `% of time in GC`, pool
  `total_usage_time` and the database's rows read in the same minutes.
- `wait_count` > 0 or `blocking_failure_count` growing → pool exhausted; before growing it, check the hold time
  (`total_usage_time` rate): high hold time with an idle database means the application holds the connection.
- `in_use` near 0, `available` at the maximum and `average_get_time` of tens of ms → connections created on demand
  (no `prefill`/`min-pool-size`); harmless at low volume, a latency cost at peaks.
- `jboss_ee_hung_thread_count` > 0 or IO busy threads at `max_pool_size` → collect thread dumps.
- Heap floor (minimum per hour) rising across a day → leak (`lenses/jvm-heap.md`); a stable floor is a healthy
  sawtooth.

## Thread dump, heap and GC on a pod

Use the remote collection scripts with the platform's own login (`references/remote-collection.md`):

```bash
scripts/remote/run.sh jvm-info         --target oc:<ns>/<pod>[:container] --show     # review first
scripts/remote/run.sh jvm-thread-dumps --target oc:<ns>/<pod> -- --count 3 --interval 10
scripts/remote/run.sh jvm-gc-sample    --target oc:<ns>/<pod> -- --seconds 60
```

(`kubectl:` for Kubernetes.) EAP images normally ship a JDK (`jcmd`); if only a JRE is present, `kill -3 1` writes
the thread dump to the container's stdout (`oc logs`). Through the CLI, inside the pod:
`$JBOSS_HOME/bin/jboss-cli.sh -c ":read-resource(include-runtime=true)"` on
`/subsystem=datasources/data-source=<ds>/statistics=pool` shows the pool counters with descriptions. A heap dump
pauses the JVM and must fit in the container's disk: ask first (rules in `SKILL.md`).

## Settings that made a difference

| Where | Setting | Effect |
|---|---|---|
| JVM | `-XX:ActiveProcessorCount=<n>` (or a CPU request ≥ the real use) | GC and pools sized for the CPUs actually used |
| JVM | `-XX:MaxRAMPercentage` instead of a fixed `-Xmx`, plus `-XX:MaxMetaspaceSize` | heap follows the container limit; metaspace bounded |
| Datasource | `min-pool-size` + `prefill=true` | no connection creation on the request path |
| Datasource | `statistics-enabled=true` | pool metrics stop reading zero |
| Datasource | `transaction-isolation=TRANSACTION_READ_COMMITTED` | explicit isolation instead of the driver default |
| Undertow | `statistics-enabled=true`, `record-request-start-time=true` | request time and processing time metrics |
