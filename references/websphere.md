# Application server: traditional WebSphere (PMI metrics in Prometheus)

The `was_*` metrics come from the PMI exporter; the usual labels are `cell`, `node`, `server`, `appname`, `servlet`,
`ejb`, `pool`, `jndiname`; check the names your exporter really publishes. For JBoss EAP/WildFly see `references/jboss.md`; for other application servers (Liberty, Spring Boot), look for equivalents (`hikaricp_*`, `jvm_*`,
`executor_*`) with the datasource's metric listing (`lenses/app-metrics-red-use.md`).

## Reference PromQL

Replace `$C` with the cell selector (e.g. `cell="MyCell"`).

| Indicator | Expression |
|---|---|
| Busy threads per pool | `max by (server,pool) (was_threadpool_active_threads{$C})` |
| Thread pool size | `max by (server,pool) (was_threadpool_size{$C})` |
| Hung threads | `max by (server) (was_threadpool_concurrentHung_threads{$C,pool="WebContainer"})` |
| Threads waiting for a connection | `max by (server) (was_connectionpool_waiting_threads{$C,jndiname="jdbc/X"})` |
| Connection pool size | `max by (server) (was_connectionpool_size{$C,jndiname="jdbc/X"})` |
| **Average connection hold time** | `sum by (server)(rate(was_connectionpool_inUse_time_seconds_total{...}[5m])) / sum by (server)(rate(was_connectionpool_inUse_total{...}[5m]))` |
| Average wait for a connection | `rate(was_connectionpool_wait_time_seconds_total[5m]) / rate(was_connectionpool_wait_total[5m])` |
| Requests/min per application | `sum by (appname)(rate(was_servlet_requests_total{$C}[5m]))*60` |
| Average time per application | `sum(rate(was_servlet_response_time_seconds_total[5m])) / sum(rate(was_servlet_requests_total[5m]))` |
| Messages/min per MDB | `sum by (ejb)(rate(was_ejb_messages_total{$C}[5m]))*60` |
| Average time per EJB/MDB | `sum by (ejb)(rate(was_ejb_response_time_seconds_total[5m])) / sum by (ejb)(rate(was_ejb_responses_total[5m]))` |
| JVM CPU | `max by (server)(process_cpu_utilization{$C})` |
| Machine CPU | `max by (node)(system_cpu_utilization{$C,server="nodeagent"})` |
| Heap | `jvm_memory_used_bytes{area="heap"} / jvm_memory_max_bytes{area="heap"}` |
| Restarts | `process_uptime_seconds` (drop = restart) |

WebSphere only provides the average response time; percentiles exist only in application logs. There is no **JMS
queue depth** metric in the PMI exporter: use the `SIBQueuePoint` MBean (`depth` attribute) through wsadmin or a JMX
exporter.

## Reading

- Connection waits = 0 and high connection hold time → the application holds the connection (work in the JVM,
  internal lock, external call). Growing the pool does not help.
- One server with twice the connection time of the others, with the same volume → local cause.
- MDB time rising on every server for the same destination → slow external destination.
- Low CPU right after a restart is not an improvement: wait for it to stabilize and compare with the same hour of the
  previous day.

## Thread dump (javacore)

Take 3 to 5, 5 to 10 s apart, during the peak, on the problematic server and on a healthy one
(`lenses/jvm-thread-dump.md`). Through wsadmin:

```
# wsadmin (Jython) connected to the Deployment Manager
jvm = AdminControl.completeObjectName('type=JVM,process=<server>,node=<node>,*')
AdminControl.invoke(jvm, 'dumpThreads')
```

Alternative on the machine: `kill -3 <pid>` (it does not bring the JVM down). The `javacore.*.txt` file goes to the
profile directory; in some environments the dump goes to `native_stderr.log`. Analyze it with
`scripts/thread_dump_summary.py javacore.*.txt` (several dumps, threads stuck across them) or
`scripts/thread-dump.sh <file>` (without Python).

## Settings that made a difference

| Where | Setting | Effect |
|---|---|---|
| Datasource | `webSphereDefaultIsolationLevel = 2` | READ COMMITTED instead of the WebSphere default (RR on SQL Server, RS on DB2) |
| `SIBJMSRAThreadPool` thread pool | fixed maximum (e.g. 40) and no "allocation beyond maximum" | MDBs do not take every connection |
| MDB activation spec | `maxConcurrency` (e.g. 10 → 5) | fewer threads per queue; watch the queue backlog |
| JVM | JAXP/Xalan properties (see `lenses/java-antipatterns.md`, item 7) | less contention on the classloader lock |
| Object cache | size in **entries** (not MB), TTL, replication | a cache with few keys does not need a large size |
| PMI | Dynamic Caching | shows whether entries leave by LRU, timeout or invalidation |

Restart one server at a time: a simultaneous restart piles up messages and makes every MDB drain at the same time.
