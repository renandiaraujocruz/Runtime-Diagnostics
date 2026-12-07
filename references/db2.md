# DB2 LUW (11.5)

## Check access

Run the `check-access` block of `scripts/sql/db2/queries.sql`. It shows the user's authorities, the database's
monitoring parameters and the event monitors with their state (1 = active).

A real survey with a monitoring user (`CONNECT` + `SYSMON` through a group):

| Item | Situation | Effect on the analysis |
|---|---|---|
| `MON_GET_*`, `SYSIBMADM.MON_*`, catalog | accessible | almost everything works |
| Lock event monitor tables | no `SELECT` (SQL0551N) | no deadlock history |
| Lock event monitor | exists, but inactive | records nothing |
| `mon_req_metrics` | `NONE` | lock wait, rows read and deadlocks **zero** per connection and for the database |
| `mon_obj_metrics` | `NONE` | buffer pool and per-table lock wait zero |
| `mon_deadlock` | `WITHOUT_HIST` | deadlock event without the transaction's previous statements |
| `locktimeout` | `-1` | endless lock wait: one stuck transaction holds the whole queue |

Generate the scripts for the DBA with `scripts/fill-template.sh` on:
- `scripts/sql/db2/01-monitor-user.sql` — `CONNECT`, `SYSMON` (or `EXECUTE` on the functions) and `SELECT` on the
  event monitor tables. In DB2 the user lives in the OS/LDAP; the script only grants access.
- `scripts/sql/db2/02-monitoring.sql` — monitoring parameters and the lock event monitor, each item with gain and
  cost.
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
- **Reserved words**: quote output aliases such as `"KEY"`, `"VALUE"`, `"TIME"` (the scripts already do).
