# Lens: triage — is there a problem now? since when? what kind?

## What to look at first

1. **Existing diagnostic dashboards** (`references/grafana.md`): application latency and throughput, pools, CPU,
   database waits. Note when the curve changed and whether it matches a deploy, configuration change, restart or load
   peak.
2. **In the database, now** (blocks `triage-now` and `blocking-now` in `scripts/sql/<database>/queries.sql`, or the
   equivalent in `lenses/database.md`): blocked sessions, longest wait, recent deadlocks, long-open transactions,
   sessions in high isolation (REPEATABLE READ/SERIALIZABLE; RS/RR on DB2), CPU.
3. **Hourly wait series** by category (lock, latch, I/O, network, CPU) — `hourly-series.sql` — to know since when.
4. **In the application runtime**: busy threads/workers per pool, connections in use and waiting, **average
   connection hold time**, CPU and memory of the process, restarts.

## Classification

| Kind | Signal | Next step |
|---|---|---|
| **Lock** | high lock wait, identifiable blocker, deadlocks | `lenses/database.md` (who causes it and who suffers) |
| **Resource** | high CPU, I/O or latch in the database; one query dominates | costly queries, plans (`EXPLAIN`), indexes |
| **Network/client** | the database delivered and the application is slow to read (`ASYNC_NETWORK_IO` on SQL Server) | look at the runtime: CPU, GC, threads (e.g. `lenses/jvm-thread-dump.md`) |
| **Outside the database** | idle database while the application waits | pools, external dependencies, locks inside the runtime |

One server in the cluster much worse than the others with the same volume → local cause (that process). All worse at
the same time → common cause (database, external dependency, load).

Record the classification with the evidence and window used; it guides which sources to dig into.
