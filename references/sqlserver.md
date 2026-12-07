# SQL Server

## Check access

Run the `check-access` block of `scripts/sql/sqlserver/queries.sql`. Expected: `view_server_state = 1`,
`view_database_state = 1`, `query_store = READ_WRITE`, both event sessions active and `blocking_threshold_s`
between 5 and 20. Whatever is missing comes from:

- `scripts/sql/sqlserver/01-login-monitor.sql` — read-only login (SQLCMD parameters `LOGIN_NAME`, `PASSWORD`,
  `DATABASES`). The password is typed by whoever runs it.
- `scripts/sql/sqlserver/02-collection.sql` — Query Store, `blocked process threshold`, Extended Events sessions
  (`monitor_blocking`, `monitor_app_errors`) and commented recommendations (each item with gain and cost for the DBA).

Typical errors: "VIEW SERVER STATE permission was denied" (item 1 is missing); Query Store `OFF` or `READ_ONLY`
(full: increase `MAX_STORAGE_SIZE_MB`). If the server already has event sessions under other names, adjust the name
in the `check-access` and `recent-deadlocks` blocks.

## Sources and what each one answers

| Question | Source | Block |
|---|---|---|
| Is there blocking now? | `sys.dm_exec_requests` | `triage-now`, `blocking-now` |
| Isolation per application server | `sys.dm_exec_sessions` | `isolation-by-host` |
| Deadlocks with both sides | `monitor_blocking` session | `recent-deadlocks` |
| Yesterday's expensive query | Query Store | `costly-queries` |
| Mass reload / single trigger | Query Store | `same-execution-count` |
| Waits by category per hour | Query Store | `hourly-series.sql` |
| Current rate without waiting for the hour to close | plan cache + `dm_os_wait_stats` | `counters.sql` + `rates.sh` |
| Tables with lock waits and escalation | `dm_db_index_operational_stats` | `lock-escalation-tables` |
| Missing indexes | `dm_db_missing_index_*` | `suggested-indexes` |
| Jobs, backup and log | `msdb`, `dm_db_log_space_usage` | `jobs-and-backup`, `transaction-log` |

## Pitfalls

- **Time filter on `fn_xe_file_target_read_file` comes back empty**: a filter straight on `timestamp_utc` is pushed
  down into the file read and fails; use `DATEADD(SECOND, 0, timestamp_utc)`. This also empties deadlock panels in
  Grafana with no visible error.
- **Reading every `.xel` file** with a wildcard takes over a minute when there are many blocking reports (e.g. another
  database with sessions stuck for hours). Read the current file or filter the noisy database in the event session
  itself.
- **Searching by text in the Query Store** (`query_sql_text LIKE`) times out on large databases: search the plan cache
  (`text-search`), take the `query_hash` and get to the `query_id`.
- **Time**: Query Store and Extended Events are in UTC; the blocks already convert to local time. Through Grafana,
  date columns arrive as epoch and `sql-grafana.sh` returns them without a time zone.
- **Read-only MCP** (the skill's `databases`, or dbhub `readonly`) only accepts one `SELECT`/`WITH`: no `DECLARE`,
  `USE`, `WAITFOR`; that is why the blocks use literals. Another database: the `database` argument or three-part names. To wait an interval between two samples, make two calls.
- **High `ASYNC_NETWORK_IO`** is not a slow network: it is the application taking long to read the result (busy
  process, large result read row by row).
- **Standard edition**: index creation is offline (blocks writes on the table) — do it at a quiet time.
- **`execution_type <> 0`** in the Query Store marks aborted executions or ones with an exception: the way to see
  INSERT errors from duplicate keys without reading logs.
