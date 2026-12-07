# DB2 LUW (11.5)

## Check access

Run the `check-access` block of `scripts/sql/db2/queries.sql` **on each database** of the connection
(`database` parameter of the MCP). It shows the user's authorities, the database's monitoring parameters, the event
monitors with their state (1 = active) and `MON_GET_EXECUTE`: which grantees hold `EXECUTE` on
`SYSPROC.MON_GET_CONNECTION` in that database. Then confirm with a real call (the `triage-now` block): **holding
`SYSMON` in `AUTHORITIES` does not prove the `MON_GET_*` functions work**. In a real survey (four databases of the
same instance, same user with `CONNECT` + `SYSMON`), they worked only in the database that had an explicit
`GRANT EXECUTE … TO GROUP <monitor group>`; in the other three they failed with SQL0551N (`EXECUTE` on
`SYSPROC.MON_GET_CONNECTION`). The fix is the `EXECUTE` block of `01-monitor-user.sql` with `GRANTEE_TYPE=GROUP`.

A real survey with a monitoring user (`CONNECT` + `SYSMON` through a group, plus `EXECUTE` on the functions):

| Item | Situation | Effect on the analysis |
|---|---|---|
| `MON_GET_*`, `SYSIBMADM.MON_*`, catalog | accessible (with `EXECUTE`) | almost everything works |
| `MON_GET_*` | SQL0551N even with `SYSMON` | no triage in that database: `EXECUTE` grants for the DBA |
| Lock event monitor tables | no `SELECT` (SQL0551N) | no deadlock history |
| Lock event monitor | exists, but inactive | records nothing |
| `mon_req_metrics` | `NONE` | lock wait, rows read, commits, executions and deadlocks **zero** in `MON_GET_DATABASE`/`MON_GET_CONNECTION`/`MON_GET_UNIT_OF_WORK` (only `TOTAL_CPU_TIME` and some waits move). Use the snapshot views, which do not depend on it: block `database-snapshot` (`SYSIBMADM.SNAPDB`) and `counters.sql` (`snapshot|` keys); history from the Prometheus exporter, if any |
| `mon_obj_metrics` | `NONE` | buffer pool and per-table lock wait zero |
| `mon_deadlock` | `WITHOUT_HIST` | deadlock event without the transaction's previous statements |
| `locktimeout` | `-1` | endless lock wait: one stuck transaction holds the whole queue |

Generate the scripts for the DBA with `scripts/fill-template.sh` on:
- `scripts/sql/db2/01-monitor-user.sql` — `CONNECT`, `SYSMON`, `EXECUTE` on the functions (needed even with
  `SYSMON`) and `SELECT` on the event monitor tables, to a `USER` or `GROUP` (`GRANTEE_TYPE`), **one run per
  database**. In DB2 the user lives in the OS/LDAP; the script only grants access.
- `scripts/sql/db2/02-monitoring.sql` — monitoring parameters and the lock event monitor, each item with gain and
  cost. Fill `PREV_*` with the current values from `check-access`: the rollback restores them.
- `scripts/sql/db2/03-historical-collection.sql` — scheduled counter collection (DB2 has no Query Store); feeds
  `hourly-series.sql`.

## Equivalences with SQL Server

| SQL Server | DB2 |
|---|---|
| `sys.dm_exec_requests` (blocking now) | `SYSIBMADM.MON_LOCKWAITS`, `MON_GET_APPL_LOCKWAIT` |
| `transaction_isolation_level` per session | `EFFECTIVE_ISOLATION` in `MON_GET_ACTIVITY` and `MON_GET_PKG_CACHE_STMT` (UR, CS, RS, RR) |
| Query Store | `MON_GET_PKG_CACHE_STMT` (cumulative since entering the cache) + historical collection |
| `blocked_process_report` | `mon_lockwait HISTORY` + `mon_lw_thresh` + `FOR LOCKING` event monitor |
| `xml_deadlock_report` | `FOR LOCKING` event monitor (`EVENT_TYPE = 'DEADLOCK'`) |
| `dm_db_index_operational_stats` | `MON_GET_TABLE`, `MON_GET_INDEX` |
| Missing indexes | none; use `db2advis` or EXPLAIN |
| `msdb` jobs | `SYSTOOLS.ADMIN_TASK_LIST`, `SYSIBMADM.DB_HISTORY` |
| Prometheus exporter | a DB2 exporter's `db2_*` metrics, when one is installed |

## Pitfalls

- **One `java.util.Timer` thread per physical connection (JCC)**: with `queryTimeout` set (JPA/EJB containers set it),
  the JCC driver keeps a `Timer` per connection by default (`timerLevelForQueryTimeOut`, connection level). A real
  case: 104 idle `Timer-N` threads, one per `T4XAConnection` (confirmed with OQL on the heap dump). Not a leak while
  the `Timer-N` numbering stays close to the count; it grows with the pool sizes.
- **`STMT_TEXT` is a CLOB**: the skill's `databases` MCP returns it as text (up to 32,000 characters); other JDBC MCPs
  return an object (`com.ibm.db2.jcc.am.co@...`). To keep results small, cut it: `VARCHAR(SUBSTR(STMT_TEXT, 1, 200), 200)`.
- **One connection per database**: a DB2 connection opens one database; the schemas inside it are all reachable.
  Several databases of the same instance are one `databases` connection with each database listed.
- **Units**: times in milliseconds, except `TOTAL_CPU_TIME` (microseconds).
- **`MON_GET_UNIT_OF_WORK` shows thousands of open UOWs** in `UOWWAIT`: pooled connections that only read. For
  transactions holding exclusive locks, filter `UOW_LOG_SPACE_USED > 0`.
- **WebSphere isolation on DB2 is RS** (read stability) when the datasource is obtained without a `resource-ref`:
  compare lock wait by isolation in the `isolation-by-query` block — a few RS statements with more wait than
  thousands in CS is the sign.
- **Member**: use `-2` (all members) in the `MON_GET_*` functions; on pureScale, sum per member.
- **`VARCHAR_FORMAT` does not accept a quoted literal** in the format (e.g. `"T"`); build it with `REPLACE`.
- **Counters reset** when the database is deactivated/reactivated; `hourly-series.sql` treats a negative difference
  as a restart.
- **No history of its own**: without the `03-historical-collection.sql` collection or the Prometheus exporter, only
  the cumulative values since activation exist. For the current rate, `counters.sql` twice + `rates.sh`.
- **`mon_req_metrics = NONE` gives zeros, not errors**: the `check-access` block flags it in `REQ_METRICS_WARNING`;
  the real database counters are in `SYSIBMADM.SNAPDB` (a real case: 4,209 commits in `MON_GET_DATABASE` against
  146.8 million in `SNAPDB` over the same activation). Read the database volume from `SNAPDB` or from the exporter.
- **A young package cache makes the ranking worthless**: `GRANT`, `REVOKE`, DDL, `RUNSTATS` and `FLUSH PACKAGE CACHE`
  invalidate the dependent statements, and a mass grant script can fill the cache with its own statements (a real
  case: 5,138 `GRANT`s pushed out the whole workload in 30 s). The `costly-queries` block shows `CACHE_AGE_MIN`
  (age of the oldest entry with executions): under 60 minutes, say the ranking covers only that window and repeat it
  later, or use the historical collection.
- **Reserved words**: quote output aliases such as `"KEY"`, `"VALUE"`, `"TIME"` (the scripts already do).
