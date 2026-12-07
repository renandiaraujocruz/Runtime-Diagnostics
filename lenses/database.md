# Lens: database telemetry — who causes it and who suffers

**Read-only**: `SELECT` on the catalog and statistics/monitoring views, results with a limit, bounded windows.
`EXPLAIN` is an allowed exception (on DB2 it writes to the explain tables: say so); never `EXPLAIN ANALYZE` on a
statement that writes, nor heavy queries in production without the user agreeing.

SQL Server and DB2 have ready-made queries with the **same block names** in `scripts/sql/sqlserver/queries.sql` and
`scripts/sql/db2/queries.sql`, and an operations reference in `references/sqlserver.md` and `references/db2.md`. For
other databases, use the sources in the table below.

## What to check

1. **Deadlocks**: both sides, the statement, the isolation level. Same statement on both sides with high isolation =
   concurrency in the application + isolation inherited from the application server (`lenses/java-antipatterns.md`).
2. **Blocking**: blocker → blocked, table, lock mode, for how long; long transactions and idle sessions with an open
   transaction.
3. **Most expensive queries** by CPU, reads, lock wait and **executions**, in the window against the baseline. A
   cheap query run thousands of times weighs more than an expensive one run rarely.
4. **Equal execution counts** across different queries (e.g. N lookup tables reread the same number of times per
   hour) → **a single trigger in the application** (cache reload).
5. **Connections**: total against maximum, per application/user, states — compare with pool size × instances.
6. **Plans** of the worst offenders: full scan on a large table, bad estimate, missing or unused index, plan change
   after statistics or a deploy.
7. **Maintenance**: jobs, log backup, nightly purges, stale statistics, growth and fragmentation.
8. **Resources**: CPU, I/O latency, buffer hit ratio, temp usage.

## Sources per database

| Database | Queries/waits | Blocking and deadlocks | History |
|---|---|---|---|
| SQL Server | `sys.dm_exec_query_stats`, `sys.dm_os_wait_stats` | `sys.dm_exec_requests`, `sys.dm_os_waiting_tasks`, Extended Events | Query Store |
| DB2 LUW | `MON_GET_PKG_CACHE_STMT`, `MON_GET_*` | `SYSIBMADM.MON_LOCKWAITS`, `FOR LOCKING` event monitor | scheduled collection (`03-historical-collection.sql`) |
| PostgreSQL | `pg_stat_statements` | `pg_stat_activity` + `pg_blocking_pids()`, `pg_locks`, `log_lock_waits` | extensions/exporter |
| Oracle | `V$SQL`, `V$SESSION` (event) | `V$SESSION.blocking_session`, alert log (deadlock) | AWR/ASH (license) |
| MySQL | `performance_schema.events_statements_summary_by_digest` | `sys.innodb_lock_waits`, `SHOW ENGINE INNODB STATUS` | `performance_schema` |

## Correlation with the application

- Application pool waits ↑ + stable active sessions in the database → pool too small or connection held/leaked in
  the application.
- Pool waits ↑ + database lock waits ↑ → contention/long transactions.
- Database CPU ↑ + one query dominating → plan regression or new volume.
- Idle database while the application waits → the bottleneck is outside the database.
