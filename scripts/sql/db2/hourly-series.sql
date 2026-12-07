-- Hourly database series in the common TIME,SERIES,VALUE format (same series as
-- scripts/sql/sqlserver/hourly-series.sql, where DB2 has an equivalent).
-- Source: the COUNTER_HISTORY table from 03-historical-collection.sql (replace MONITOR with the schema used).
-- Difference between the last collection of each hour and the last one of the previous hour; if the
-- counter went down (database reactivated), uses the hour's value. Adjust the hours (<--).
-- Series: executions, cpu_s, reads_mi, commits, deadlocks, lock_timeouts, lock_wait_s,
--         io_wait_s (POOL_READ), log_wait_s (LOG_DISK), network_wait_s (TCPIP_SEND)
-- Without the historical collection, use the Prometheus exporter metrics (db2_*) with prometheus-csv.sh.
WITH LAST_OF_HOUR AS (
  SELECT COUNTER_KEY, METRIC, TIMESTAMP(DATE(COLLECTED_AT), TIME(HOUR(COLLECTED_AT) || ':00:00')) AS HOUR_START,
         COUNTER_VALUE, ROW_NUMBER() OVER (PARTITION BY COUNTER_KEY, METRIC, DATE(COLLECTED_AT), HOUR(COLLECTED_AT) ORDER BY COLLECTED_AT DESC) AS RN
  FROM MONITOR.COUNTER_HISTORY                                             -- <-- schema
  WHERE (COUNTER_KEY LIKE 'database|%' OR COUNTER_KEY LIKE 'wait|%')
    AND COLLECTED_AT >= CURRENT TIMESTAMP - 49 HOURS),                     -- <-- hours (+1)
DELTA AS (
  SELECT COUNTER_KEY, METRIC, HOUR_START,
         COUNTER_VALUE - LAG(COUNTER_VALUE) OVER (PARTITION BY COUNTER_KEY, METRIC ORDER BY HOUR_START) AS DIFF, COUNTER_VALUE
  FROM LAST_OF_HOUR WHERE RN = 1),
NORMALIZED AS (
  SELECT HOUR_START,
         CASE WHEN COUNTER_KEY LIKE 'database|%' THEN METRIC ELSE 'wait_' || LOWER(SUBSTR(COUNTER_KEY, 6)) END AS NAME,
         CASE WHEN DIFF < 0 THEN COUNTER_VALUE ELSE DIFF END AS V
  FROM DELTA WHERE DIFF IS NOT NULL)
SELECT REPLACE(VARCHAR_FORMAT(HOUR_START, 'YYYY-MM-DD HH24:MI:SS'), ' ', 'T') AS "TIME",
       CASE NAME WHEN 'cpu_us' THEN 'cpu_s' WHEN 'reads' THEN 'reads_mi' WHEN 'wait_lock' THEN 'lock_wait_s'
                 WHEN 'wait_pool_read' THEN 'io_wait_s' WHEN 'wait_log_disk' THEN 'log_wait_s'
                 WHEN 'wait_tcpip_send' THEN 'network_wait_s' WHEN 'wait_total' THEN 'total_wait_s' ELSE NAME END AS SERIES,
       DEC(CASE WHEN NAME = 'cpu_us' THEN V / 1e6 WHEN NAME = 'reads' THEN V / 1e6
                WHEN NAME LIKE 'wait_%' THEN V / 1e3 ELSE V END, 18, 3) AS "VALUE"
FROM NORMALIZED
ORDER BY 1, 2;
