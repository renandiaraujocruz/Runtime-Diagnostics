-- =====================================================================================
-- Diagnostic queries - SQL Server (SELECT/WITH only; they work with an MCP in read-only
-- mode). Run connected to the application database. Block names are the same as in
-- scripts/sql/db2/queries.sql. Adjust the literals marked with <-- (hours, login, top).
-- Time: Query Store and Extended Events use UTC; results already come out in local time
-- via DATEADD(MINUTE, DATEDIFF(MINUTE, SYSUTCDATETIME(), SYSDATETIME()), ...).
-- =====================================================================================

-- @block check-access
SELECT SUSER_SNAME() AS login_name, DB_NAME() AS database_name,
       HAS_PERMS_BY_NAME(NULL, NULL, 'VIEW SERVER STATE') AS view_server_state,
       HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'VIEW DATABASE STATE') AS view_database_state,
       (SELECT actual_state_desc FROM sys.database_query_store_options) AS query_store,
       (SELECT COUNT(*) FROM sys.dm_xe_sessions WHERE name IN ('monitor_blocking', 'monitor_app_errors')) AS active_xe_sessions,
       (SELECT CAST(value_in_use AS int) FROM sys.configurations WHERE name = 'blocked process threshold (s)') AS blocking_threshold_s;

-- @block triage-now
SELECT
  (SELECT COUNT(*) FROM sys.dm_exec_requests WHERE blocking_session_id > 0 AND database_id = DB_ID()) AS blocked_sessions,
  (SELECT ISNULL(MAX(wait_time), 0) / 1000 FROM sys.dm_exec_requests WHERE blocking_session_id > 0 AND database_id = DB_ID()) AS longest_wait_s,
  (SELECT COUNT(*) FROM sys.dm_tran_active_transactions at JOIN sys.dm_tran_session_transactions st ON st.transaction_id = at.transaction_id
     JOIN sys.dm_exec_sessions s ON s.session_id = st.session_id
   WHERE s.is_user_process = 1 AND st.is_user_transaction = 1 AND s.database_id = DB_ID()
     AND at.transaction_begin_time < DATEADD(SECOND, -60, GETDATE())) AS transactions_over_60s,
  (SELECT COUNT(*) FROM sys.dm_exec_sessions WHERE is_user_process = 1 AND database_id = DB_ID() AND transaction_isolation_level IN (3, 4)) AS high_isolation_sessions,
  (SELECT COUNT(*) FROM sys.dm_exec_sessions WHERE is_user_process = 1 AND database_id = DB_ID()) AS user_sessions;

-- @block isolation-by-host
-- 1 = READ UNCOMMITTED, 2 = READ COMMITTED, 3 = REPEATABLE READ, 4 = SERIALIZABLE, 5 = SNAPSHOT
SELECT s.host_name AS host, s.login_name AS login_name, s.transaction_isolation_level AS isolation,
       COUNT(*) AS sessions, MIN(s.login_time) AS connected_since
FROM sys.dm_exec_sessions s
WHERE s.is_user_process = 1 AND s.database_id = DB_ID()
GROUP BY s.host_name, s.login_name, s.transaction_isolation_level
ORDER BY host, isolation;

-- @block blocking-now
SELECT r.session_id AS blocked, r.blocking_session_id AS blocker, DB_NAME(r.database_id) AS database_name,
       s.host_name AS host, r.wait_type, r.wait_time / 1000 AS wait_s, r.wait_resource AS resource,
       LEFT(t.text, 200) AS blocked_command,
       (SELECT LEFT(t2.text, 200) FROM sys.dm_exec_connections c2 CROSS APPLY sys.dm_exec_sql_text(c2.most_recent_sql_handle) t2
         WHERE c2.session_id = r.blocking_session_id) AS blocker_last_command
FROM sys.dm_exec_requests r
JOIN sys.dm_exec_sessions s ON s.session_id = r.session_id
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) t
WHERE r.blocking_session_id > 0
ORDER BY r.wait_time DESC;

-- @block recent-deadlocks
-- A time filter directly on timestamp_utc inside fn_xe_file_target_read_file comes back empty
-- (buggy pushdown); DATEADD(SECOND, 0, ...) forces the filter after the read.
-- Reads only the session's current file: with many blocking reports, reading every file
-- (*.xel wildcard) takes over a minute. For the full history use system_health.
WITH f AS (
  SELECT CAST(t.target_data AS xml).value('(EventFileTarget/File/@name)[1]', 'nvarchar(400)') AS file_path
  FROM sys.dm_xe_session_targets t JOIN sys.dm_xe_sessions s ON s.address = t.event_session_address
  WHERE s.name = 'monitor_blocking' AND t.target_name = 'event_file')
SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, SYSUTCDATETIME(), SYSDATETIME()), DATEADD(SECOND, 0, x.timestamp_utc)) AS event_time,
       x.object_name AS event, CAST(x.event_data AS xml) AS detail
FROM f CROSS APPLY sys.fn_xe_file_target_read_file(f.file_path, NULL, NULL, NULL) x
WHERE x.object_name = 'xml_deadlock_report'
  AND DATEADD(SECOND, 0, x.timestamp_utc) >= DATEADD(HOUR, -24, SYSUTCDATETIME())   -- <-- hours
ORDER BY event_time DESC;

-- @block open-transactions
SELECT s.session_id, s.host_name AS host, s.login_name AS login_name, s.status,
       DATEDIFF(SECOND, at.transaction_begin_time, GETDATE()) AS open_for_s,
       s.transaction_isolation_level AS isolation, LEFT(t.text, 200) AS last_command
FROM sys.dm_tran_active_transactions at
JOIN sys.dm_tran_session_transactions st ON st.transaction_id = at.transaction_id
JOIN sys.dm_exec_sessions s ON s.session_id = st.session_id
JOIN sys.dm_exec_connections c ON c.session_id = s.session_id
OUTER APPLY sys.dm_exec_sql_text(c.most_recent_sql_handle) t
WHERE s.is_user_process = 1 AND at.transaction_begin_time < DATEADD(SECOND, -60, GETDATE())
ORDER BY open_for_s DESC;

-- @block costly-queries
-- Query Store, last N hours. Order by the column of interest (cpu_s, reads_mi, lock_s, executions).
WITH rs AS (
  SELECT p.query_id, SUM(r.count_executions) AS executions,
         SUM(r.avg_cpu_time * r.count_executions) / 1e6 AS cpu_s,
         SUM(r.avg_duration * r.count_executions) / 1e6 AS duration_s,
         SUM(r.avg_logical_io_reads * r.count_executions) / 1e6 AS reads_mi,
         SUM(CASE WHEN r.execution_type <> 0 THEN r.count_executions ELSE 0 END) AS failed_executions
  FROM sys.query_store_runtime_stats r
  JOIN sys.query_store_plan p ON p.plan_id = r.plan_id
  JOIN sys.query_store_runtime_stats_interval i ON i.runtime_stats_interval_id = r.runtime_stats_interval_id
  WHERE i.start_time >= DATEADD(HOUR, -24, SYSUTCDATETIME())   -- <-- hours
  GROUP BY p.query_id),
lk AS (
  SELECT p.query_id, SUM(w.total_query_wait_time_ms) / 1000.0 AS lock_s
  FROM sys.query_store_wait_stats w
  JOIN sys.query_store_plan p ON p.plan_id = w.plan_id
  JOIN sys.query_store_runtime_stats_interval i ON i.runtime_stats_interval_id = w.runtime_stats_interval_id
  WHERE w.wait_category_desc = 'Lock' AND i.start_time >= DATEADD(HOUR, -24, SYSUTCDATETIME())   -- <-- hours
  GROUP BY p.query_id)
SELECT TOP (25) rs.query_id, rs.executions, CAST(rs.cpu_s AS decimal(12,1)) AS cpu_s,
       CAST(rs.duration_s / NULLIF(rs.executions, 0) * 1000 AS decimal(12,1)) AS avg_ms,
       CAST(rs.reads_mi AS decimal(12,1)) AS reads_mi, CAST(ISNULL(lk.lock_s, 0) AS decimal(12,1)) AS lock_s,
       rs.failed_executions, LEFT(qt.query_sql_text, 150) AS query_text
FROM rs LEFT JOIN lk ON lk.query_id = rs.query_id
JOIN sys.query_store_query q ON q.query_id = rs.query_id
JOIN sys.query_store_query_text qt ON qt.query_text_id = q.query_text_id
ORDER BY rs.cpu_s DESC;   -- <-- criterion

-- @block same-execution-count
-- Different queries with the same execution count in the same hour usually share a single
-- trigger in the application (e.g. a full cache reload). Lists groups of 3+ queries.
WITH h AS (
  SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, SYSUTCDATETIME(), SYSDATETIME()), i.start_time) AS hour_start, p.query_id, SUM(r.count_executions) AS executions
  FROM sys.query_store_runtime_stats r
  JOIN sys.query_store_plan p ON p.plan_id = r.plan_id
  JOIN sys.query_store_runtime_stats_interval i ON i.runtime_stats_interval_id = r.runtime_stats_interval_id
  WHERE i.start_time >= DATEADD(HOUR, -6, SYSUTCDATETIME())   -- <-- hours
  GROUP BY i.start_time, p.query_id
  HAVING SUM(r.count_executions) >= 100)
SELECT hour_start, executions, COUNT(*) AS queries, STRING_AGG(CAST(query_id AS varchar(20)), ',') AS query_ids
FROM h GROUP BY hour_start, executions HAVING COUNT(*) >= 3
ORDER BY hour_start DESC, queries DESC;

-- @block text-search
-- Searching a query by text in the Query Store times out on large databases; search the
-- plan cache and use the query_hash to get to the query_id.
SELECT TOP (20) qs.query_hash, SUM(qs.execution_count) AS executions, MIN(qs.creation_time) AS since,
       MAX(qs.last_execution_time) AS last_run, LEFT(MAX(t.text), 200) AS query_text
FROM sys.dm_exec_query_stats qs CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) t
WHERE t.text LIKE '%TABLE_OR_SNIPPET%' AND t.text NOT LIKE '%dm_exec_query_stats%'   -- <-- snippet
GROUP BY qs.query_hash ORDER BY executions DESC;
-- Then: SELECT query_id FROM sys.query_store_query WHERE query_hash = 0x...;

-- @block lock-escalation-tables
SELECT OBJECT_NAME(o.object_id) AS table_name, i.name AS index_name, o.row_lock_wait_count AS row_lock_waits,
       o.row_lock_wait_in_ms / 1000 AS row_lock_wait_s, o.index_lock_promotion_count AS escalations,
       o.page_latch_wait_count AS latch_waits
FROM sys.dm_db_index_operational_stats(DB_ID(), NULL, NULL, NULL) o
JOIN sys.indexes i ON i.object_id = o.object_id AND i.index_id = o.index_id
WHERE o.row_lock_wait_count > 0 OR o.index_lock_promotion_count > 0
ORDER BY o.row_lock_wait_in_ms DESC;

-- @block suggested-indexes
SELECT TOP (20) OBJECT_NAME(d.object_id) AS table_name, d.equality_columns, d.inequality_columns,
       d.included_columns, s.user_seeks + s.user_scans AS uses,
       CAST(s.avg_total_user_cost * s.avg_user_impact * (s.user_seeks + s.user_scans) / 100 AS bigint) AS estimated_gain
FROM sys.dm_db_missing_index_details d
JOIN sys.dm_db_missing_index_groups g ON g.index_handle = d.index_handle
JOIN sys.dm_db_missing_index_group_stats s ON s.group_handle = g.index_group_handle
WHERE d.database_id = DB_ID()
ORDER BY estimated_gain DESC;

-- @block jobs-and-backup
SELECT j.name AS job, h.run_date, h.run_time, h.run_duration,
       CASE h.run_status WHEN 0 THEN 'failed' WHEN 1 THEN 'succeeded' WHEN 3 THEN 'canceled' ELSE CAST(h.run_status AS varchar) END AS outcome
FROM msdb.dbo.sysjobs j JOIN msdb.dbo.sysjobhistory h ON h.job_id = j.job_id
WHERE h.step_id = 0 AND h.run_date >= CONVERT(int, CONVERT(char(8), DATEADD(DAY, -7, GETDATE()), 112))   -- <-- days
ORDER BY h.run_date DESC, h.run_time DESC;

-- @block transaction-log
SELECT DB_NAME() AS database_name, d.recovery_model_desc AS recovery_model, d.log_reuse_wait_desc AS log_reuse_wait,
       CAST(l.total_log_size_in_bytes / 1073741824.0 AS decimal(10,1)) AS log_gb, CAST(l.used_log_space_in_percent AS decimal(5,1)) AS used_pct,
       (SELECT MAX(backup_finish_date) FROM msdb.dbo.backupset WHERE database_name = DB_NAME() AND type = 'L') AS last_log_backup,
       (SELECT MAX(backup_finish_date) FROM msdb.dbo.backupset WHERE database_name = DB_NAME() AND type = 'D') AS last_full_backup
FROM sys.databases d CROSS JOIN sys.dm_db_log_space_usage l WHERE d.database_id = DB_ID();

-- @block configuration
SELECT c.name AS setting, CAST(c.value_in_use AS varchar(30)) AS value FROM sys.configurations c
WHERE c.name IN ('cost threshold for parallelism', 'max degree of parallelism', 'blocked process threshold (s)', 'max server memory (MB)')
UNION ALL SELECT 'is_read_committed_snapshot_on', CAST(is_read_committed_snapshot_on AS varchar) FROM sys.databases WHERE database_id = DB_ID()
UNION ALL SELECT 'is_auto_update_stats_async_on', CAST(is_auto_update_stats_async_on AS varchar) FROM sys.databases WHERE database_id = DB_ID();
