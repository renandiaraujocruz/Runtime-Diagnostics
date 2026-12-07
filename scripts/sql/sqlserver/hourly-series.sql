-- Hourly database series in the common time,series,value format (same series in scripts/sql/db2/hourly-series.sql).
-- Source: Query Store of the current database. Adjust the hours (<--). time in local time, start of the hour.
-- Series: executions, cpu_s, duration_s, reads_mi, lock_wait_s, latch_wait_s, io_wait_s,
--         network_wait_s, parallelism_wait_s, cpu_wait_s
WITH i AS (
  SELECT runtime_stats_interval_id, DATEADD(MINUTE, DATEDIFF(MINUTE, SYSUTCDATETIME(), SYSDATETIME()), CAST(start_time AS datetime2(0))) AS [time]
  FROM sys.query_store_runtime_stats_interval
  WHERE start_time >= DATEADD(HOUR, -48, SYSUTCDATETIME())),   -- <-- hours
workload AS (
  SELECT i.[time], SUM(r.count_executions) AS executions, SUM(r.avg_cpu_time * r.count_executions) / 1e6 AS cpu_s,
         SUM(r.avg_duration * r.count_executions) / 1e6 AS duration_s, SUM(r.avg_logical_io_reads * r.count_executions) / 1e6 AS reads_mi
  FROM sys.query_store_runtime_stats r JOIN i ON i.runtime_stats_interval_id = r.runtime_stats_interval_id
  GROUP BY i.[time]),
waits AS (
  SELECT i.[time],
         SUM(CASE WHEN w.wait_category_desc = 'Lock' THEN w.total_query_wait_time_ms END) / 1000.0 AS lock_wait_s,
         SUM(CASE WHEN w.wait_category_desc = 'Latch' THEN w.total_query_wait_time_ms END) / 1000.0 AS latch_wait_s,
         SUM(CASE WHEN w.wait_category_desc = 'Buffer IO' THEN w.total_query_wait_time_ms END) / 1000.0 AS io_wait_s,
         SUM(CASE WHEN w.wait_category_desc = 'Network IO' THEN w.total_query_wait_time_ms END) / 1000.0 AS network_wait_s,
         SUM(CASE WHEN w.wait_category_desc = 'Parallelism' THEN w.total_query_wait_time_ms END) / 1000.0 AS parallelism_wait_s,
         SUM(CASE WHEN w.wait_category_desc = 'CPU' THEN w.total_query_wait_time_ms END) / 1000.0 AS cpu_wait_s
  FROM sys.query_store_wait_stats w JOIN i ON i.runtime_stats_interval_id = w.runtime_stats_interval_id
  GROUP BY i.[time])
SELECT CONVERT(varchar(19), v.[time], 126) AS [time], v.series, CAST(ISNULL(v.value, 0) AS decimal(18,3)) AS value
FROM (
  SELECT c.[time], x.series, x.value
  FROM workload c LEFT JOIN waits e ON e.[time] = c.[time]
  CROSS APPLY (VALUES ('executions', CAST(c.executions AS float)), ('cpu_s', c.cpu_s), ('duration_s', c.duration_s), ('reads_mi', c.reads_mi),
                      ('lock_wait_s', e.lock_wait_s), ('latch_wait_s', e.latch_wait_s), ('io_wait_s', e.io_wait_s),
                      ('network_wait_s', e.network_wait_s), ('parallelism_wait_s', e.parallelism_wait_s), ('cpu_wait_s', e.cpu_wait_s)) x(series, value)
) v
ORDER BY v.[time], v.series;
