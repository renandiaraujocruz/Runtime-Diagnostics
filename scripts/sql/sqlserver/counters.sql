-- Snapshot of cumulative counters in the common key,metric,value format (same format as
-- scripts/sql/db2/counters.sql). Run it twice with an interval and pass both CSVs to
-- scripts/rates.sh, which computes the per-second rate of each key.
-- Keys: database|<database metric>, wait|<type>, query|<query_hash>, table|<name>.
SELECT 'database|' + DB_NAME() AS [key], x.metric, x.value
FROM (SELECT SUM(CAST(execution_count AS bigint)) AS executions, SUM(total_worker_time) AS cpu_us,
             SUM(total_logical_reads) AS reads, SUM(total_elapsed_time) AS duration_us
      FROM sys.dm_exec_query_stats) q
CROSS APPLY (VALUES ('executions', CAST(q.executions AS float)), ('cpu_us', q.cpu_us), ('reads', q.reads), ('duration_us', q.duration_us)) x(metric, value)
UNION ALL
SELECT 'wait|' + wait_type, 'wait_ms', CAST(wait_time_ms AS float)
FROM sys.dm_os_wait_stats
WHERE wait_type IN ('LCK_M_S', 'LCK_M_U', 'LCK_M_X', 'LCK_M_IX', 'LCK_M_IS', 'PAGELATCH_EX', 'PAGELATCH_SH', 'PAGEIOLATCH_SH',
                    'ASYNC_NETWORK_IO', 'CXPACKET', 'CXCONSUMER', 'SOS_SCHEDULER_YIELD', 'WRITELOG')
UNION ALL
SELECT 'query|' + CONVERT(varchar(20), qs.query_hash, 1), x.metric, x.value
FROM (SELECT TOP (200) query_hash, SUM(CAST(execution_count AS bigint)) AS executions, SUM(total_worker_time) AS cpu_us, SUM(total_logical_reads) AS reads
      FROM sys.dm_exec_query_stats GROUP BY query_hash ORDER BY SUM(total_worker_time) DESC) qs
CROSS APPLY (VALUES ('executions', CAST(qs.executions AS float)), ('cpu_us', qs.cpu_us), ('reads', qs.reads)) x(metric, value)
UNION ALL
SELECT 'table|' + OBJECT_NAME(o.object_id), x.metric, x.value
FROM (SELECT object_id, SUM(row_lock_wait_in_ms) AS lock_ms, SUM(range_scan_count) AS scans, SUM(leaf_insert_count + leaf_update_count + leaf_delete_count) AS writes
      FROM sys.dm_db_index_operational_stats(DB_ID(), NULL, NULL, NULL) WHERE index_id IN (0, 1) GROUP BY object_id) o
CROSS APPLY (VALUES ('lock_wait_ms', CAST(o.lock_ms AS float)), ('scans', o.scans), ('writes', o.writes)) x(metric, value)
WHERE o.lock_ms > 0 OR o.scans > 0;
