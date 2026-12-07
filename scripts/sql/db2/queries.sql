-- =====================================================================================
-- Diagnostic queries - DB2 LUW 11.5 (SELECT only; they work with a read-only JDBC MCP).
-- Same block names as scripts/sql/sqlserver/queries.sql. They need CONNECT and SYSMON
-- (or EXECUTE on the MON_GET_* functions). Adjust the literals marked with <--.
-- Times: *_TIME in milliseconds, except TOTAL_CPU_TIME (microseconds).
-- Per-connection and database lock/row metrics are ZERO with mon_req_metrics = NONE;
-- package cache metrics depend on mon_act_metrics (BASE). See the check-access block.
-- =====================================================================================

-- @block check-access
SELECT CURRENT USER AS LOGIN_NAME, CURRENT SERVER AS DATABASE_NAME,
       (SELECT LISTAGG(RTRIM(AUTHORITY), ',') FROM TABLE(SYSPROC.AUTH_LIST_AUTHORITIES_FOR_AUTHID(CURRENT USER, 'U')) A
         WHERE 'Y' IN (A.D_USER, A.D_GROUP, A.D_PUBLIC, A.ROLE_USER, A.ROLE_GROUP, A.ROLE_PUBLIC)) AS AUTHORITIES,
       (SELECT LISTAGG(RTRIM(NAME) || '=' || RTRIM(VALUE), ', ') FROM SYSIBMADM.DBCFG
         WHERE NAME IN ('mon_req_metrics', 'mon_act_metrics', 'mon_obj_metrics', 'mon_deadlock', 'mon_lockwait', 'mon_lw_thresh', 'mon_locktimeout', 'locktimeout', 'cur_commit')) AS MONITORING_CONFIG,
       (SELECT LISTAGG(RTRIM(EVMONNAME) || '(' || RTRIM(TARGET_TYPE) || ',state=' || CHAR(EVENT_MON_STATE(EVMONNAME)) || ')', ', ')
          FROM SYSCAT.EVENTMONITORS) AS EVENT_MONITORS,
       -- SYSMON in AUTHORITIES does not prove MON_GET_* works: list who holds EXECUTE in THIS database
       -- and confirm with the triage-now block (SQL0551N = EXECUTE missing; see references/db2.md)
       (SELECT COALESCE(LISTAGG(RTRIM(A.GRANTEE) || '(' || A.GRANTEETYPE || ')', ','), 'none')
          FROM SYSCAT.ROUTINEAUTH A JOIN SYSCAT.ROUTINES R ON R.SPECIFICNAME = A.SPECIFICNAME AND R.ROUTINESCHEMA = A.SCHEMA
         WHERE R.ROUTINESCHEMA = 'SYSPROC' AND R.ROUTINENAME = 'MON_GET_CONNECTION' AND A.EXECUTEAUTH IN ('Y', 'G')) AS MON_GET_EXECUTE,
       (SELECT CASE WHEN RTRIM(VALUE) = 'NONE' THEN 'mon_req_metrics=NONE: MON_GET_DATABASE/CONNECTION/UOW counters read ZERO; use the database-snapshot block (SYSIBMADM.SNAPDB) or the exporter'
                    ELSE 'ok' END FROM SYSIBMADM.DBCFG WHERE NAME = 'mon_req_metrics') AS REQ_METRICS_WARNING
FROM SYSIBM.SYSDUMMY1;

-- @block database-snapshot
-- Database counters from the snapshot view: they do not depend on mon_req_metrics (with NONE, MON_GET_DATABASE
-- reads zero). Cumulative since DB_CONN_TIME (activation). Two samples + scripts/rates.sh for the current rate
-- (counters.sql already includes these values under the snapshot| keys).
SELECT DB_CONN_TIME AS ACTIVATED_AT, CURRENT TIMESTAMP AS SAMPLE_TIME,
       COMMIT_SQL_STMTS AS COMMITS, ROLLBACK_SQL_STMTS AS ROLLBACKS, SELECT_SQL_STMTS AS SELECTS, UID_SQL_STMTS AS WRITES_STMTS,
       ROWS_READ, ROWS_SELECTED, LOCK_WAITS, LOCK_WAIT_TIME / 1000 AS LOCK_WAIT_S, LOCK_TIMEOUTS, DEADLOCKS, LOCK_ESCALS AS ESCALATIONS,
       APPLS_CUR_CONS AS CONNECTIONS, CONNECTIONS_TOP, PKG_CACHE_LOOKUPS, PKG_CACHE_INSERTS,
       DEC(100.0 * PKG_CACHE_INSERTS / NULLIF(PKG_CACHE_LOOKUPS, 0), 5, 1) AS PKG_CACHE_INSERT_PCT,
       SORT_OVERFLOWS, TOTAL_SORTS
FROM SYSIBMADM.SNAPDB;

-- @block triage-now
SELECT
  (SELECT COUNT(*) FROM SYSIBMADM.MON_LOCKWAITS) AS BLOCKED_SESSIONS,
  (SELECT COALESCE(MAX(LOCK_WAIT_ELAPSED_TIME), 0) FROM SYSIBMADM.MON_LOCKWAITS) AS LONGEST_WAIT_S,
  -- Only transactions that already wrote (UOW_LOG_SPACE_USED > 0): pooled connections in UOWWAIT
  -- without writes show up by the thousands and do not hold exclusive locks
  (SELECT COUNT(*) FROM TABLE(MON_GET_UNIT_OF_WORK(NULL, -2)) U
    WHERE U.UOW_START_TIME IS NOT NULL AND U.UOW_STOP_TIME IS NULL AND U.UOW_LOG_SPACE_USED > 0
      AND U.UOW_START_TIME < CURRENT TIMESTAMP - 60 SECONDS) AS TRANSACTIONS_OVER_60S,
  (SELECT COUNT(*) FROM TABLE(MON_GET_ACTIVITY(NULL, -2)) A WHERE A.EFFECTIVE_ISOLATION IN ('RR', 'RS')) AS HIGH_ISOLATION_ACTIVITIES,
  (SELECT COUNT(*) FROM TABLE(MON_GET_CONNECTION(NULL, -2))) AS CONNECTIONS,
  (SELECT LOG_UTILIZATION_PERCENT FROM SYSIBMADM.MON_TRANSACTION_LOG_UTILIZATION FETCH FIRST 1 ROW ONLY) AS LOG_USED_PCT
FROM SYSIBM.SYSDUMMY1;

-- @block isolation-by-host
-- Isolation of the activities running now, per application server. On DB2, the WebSphere
-- default is RS (read stability), which holds read locks until the end of the transaction.
SELECT C.CLIENT_HOSTNAME AS HOST, C.SESSION_AUTH_ID AS LOGIN_NAME, A.EFFECTIVE_ISOLATION AS ISOLATION, COUNT(*) AS ACTIVITIES
FROM TABLE(MON_GET_ACTIVITY(NULL, -2)) A
JOIN TABLE(MON_GET_CONNECTION(NULL, -2)) C ON C.APPLICATION_HANDLE = A.APPLICATION_HANDLE AND C.MEMBER = A.MEMBER
GROUP BY C.CLIENT_HOSTNAME, C.SESSION_AUTH_ID, A.EFFECTIVE_ISOLATION
ORDER BY HOST, ISOLATION;

-- @block isolation-by-query
-- Cumulative executions in the package cache by effective isolation (since each statement entered the cache).
SELECT EFFECTIVE_ISOLATION AS ISOLATION, COUNT(*) AS STATEMENTS, SUM(NUM_EXECUTIONS) AS EXECUTIONS,
       SUM(LOCK_WAIT_TIME) / 1000 AS LOCK_WAIT_S
FROM TABLE(MON_GET_PKG_CACHE_STMT(NULL, NULL, NULL, -2))
GROUP BY EFFECTIVE_ISOLATION ORDER BY EXECUTIONS DESC;

-- @block blocking-now
SELECT W.REQ_APPLICATION_HANDLE AS BLOCKED, W.HLD_APPLICATION_HANDLE AS BLOCKER,
       RTRIM(W.TABSCHEMA) || '.' || RTRIM(W.TABNAME) AS TABLE_NAME, W.LOCK_OBJECT_TYPE AS OBJECT_TYPE,
       W.LOCK_MODE AS MODE_HELD, W.LOCK_MODE_REQUESTED AS MODE_REQUESTED, W.LOCK_WAIT_ELAPSED_TIME AS WAIT_S,
       W.REQ_USERID AS BLOCKED_USER, W.HLD_USERID AS BLOCKER_USER,
       VARCHAR(SUBSTR(W.REQ_STMT_TEXT, 1, 200), 200) AS BLOCKED_COMMAND, VARCHAR(SUBSTR(W.HLD_CURRENT_STMT_TEXT, 1, 200), 200) AS BLOCKER_COMMAND
FROM SYSIBMADM.MON_LOCKWAITS W
ORDER BY W.LOCK_WAIT_ELAPSED_TIME DESC;

-- @block recent-deadlocks
-- Needs an active FOR LOCKING event monitor writing to tables, and SELECT on its tables
-- (scripts/sql/db2/02-monitoring.sql). Adjust the schema/name (<--).
SELECT E.EVENT_TIMESTAMP AS EVENT_TIME, E.EVENT_TYPE AS EVENT, E.EVENT_ID,
       P.PARTICIPANT_NO, P.APPLICATION_HANDLE, P.AUTH_ID AS LOGIN_NAME, P.CLIENT_HOSTNAME AS HOST,
       RTRIM(P.TABLE_SCHEMA) || '.' || RTRIM(P.TABLE_NAME) AS TABLE_NAME, P.LOCK_MODE, P.LOCK_MODE_REQUESTED
FROM IBM_RTMON.LOCK_EVENT E                                   -- <-- monitor table
JOIN IBM_RTMON.LOCK_PARTICIPANTS P ON P.XMLID = E.XMLID       -- <-- monitor table
WHERE E.EVENT_TYPE = 'DEADLOCK' AND E.EVENT_TIMESTAMP >= CURRENT TIMESTAMP - 24 HOURS   -- <-- hours
ORDER BY E.EVENT_TIMESTAMP DESC, E.EVENT_ID, P.PARTICIPANT_NO;

-- @block open-transactions
-- Transactions open for more than 60 s that already wrote to the log (they hold exclusive locks).
-- To also see read-only ones (common in pools with autocommit off), drop the LOG filter.
SELECT U.APPLICATION_HANDLE, U.CLIENT_HOSTNAME AS HOST, U.SESSION_AUTH_ID AS LOGIN_NAME, U.WORKLOAD_OCCURRENCE_STATE AS STATE,
       TIMESTAMPDIFF(2, CHAR(CURRENT TIMESTAMP - U.UOW_START_TIME)) AS OPEN_FOR_S,
       U.UOW_LOG_SPACE_USED / 1024 AS LOG_KB, U.LOCK_WAIT_TIME AS LOCK_WAIT_MS, U.APPLICATION_NAME
FROM TABLE(MON_GET_UNIT_OF_WORK(NULL, -2)) U
WHERE U.UOW_START_TIME IS NOT NULL AND U.UOW_STOP_TIME IS NULL AND U.UOW_START_TIME < CURRENT TIMESTAMP - 60 SECONDS
  AND U.UOW_LOG_SPACE_USED > 0
ORDER BY U.UOW_START_TIME
FETCH FIRST 50 ROWS ONLY;

-- @block costly-queries
-- Package cache: cumulative since the statement entered the cache (there is no hour window as in
-- the Query Store; for history, scripts/sql/db2/03-historical-collection.sql).
-- CACHE_AGE_MIN = age of the oldest entry that has executions, and DDL_GRANT_PCT = share of the cache taken by
-- GRANT/REVOKE/DDL. Under 60 min or a high share: the cache was invalidated or flooded (grant script, DDL, RUNSTATS,
-- FLUSH PACKAGE CACHE) and the ranking covers only that window; say so and repeat later (references/db2.md).
WITH C AS (SELECT * FROM TABLE(MON_GET_PKG_CACHE_STMT(NULL, NULL, NULL, -2))),
AGE AS (SELECT TIMESTAMPDIFF(4, CHAR(CURRENT TIMESTAMP - MIN(CASE WHEN NUM_EXECUTIONS > 0 THEN INSERT_TIMESTAMP END))) AS CACHE_AGE_MIN,
               DEC(100.0 * SUM(CASE WHEN SUBSTR(LTRIM(STMT_TEXT), 1, 6) IN ('GRANT ', 'REVOKE', 'CREATE', 'ALTER ', 'DROP  ', 'DROP T', 'DROP I', 'DROP V')
                                    THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0), 5, 1) AS DDL_GRANT_PCT
        FROM C)
SELECT AGE.CACHE_AGE_MIN, AGE.DDL_GRANT_PCT,
       NUM_EXECUTIONS AS EXECUTIONS, DEC(TOTAL_CPU_TIME / 1e6, 12, 1) AS CPU_S,
       DEC(STMT_EXEC_TIME / NULLIF(NUM_EXECUTIONS, 0), 12, 1) AS AVG_MS,
       DEC(ROWS_READ / 1e6, 14, 1) AS ROWS_READ_MI, DEC(LOCK_WAIT_TIME / 1000.0, 12, 1) AS LOCK_S,
       LOCK_WAITS, DEADLOCKS, LOCK_TIMEOUTS, EFFECTIVE_ISOLATION AS ISOLATION, INSERT_TIMESTAMP AS IN_CACHE_SINCE,
       HEX(EXECUTABLE_ID) AS EXECUTABLE_ID, VARCHAR(SUBSTR(STMT_TEXT, 1, 150), 150) AS QUERY_TEXT
FROM C, AGE
ORDER BY TOTAL_CPU_TIME DESC   -- <-- criterion: ROWS_READ, LOCK_WAIT_TIME, NUM_EXECUTIONS
FETCH FIRST 25 ROWS ONLY;

-- @block same-execution-count
-- Different statements with the same cumulative execution count usually share a single trigger
-- in the application (e.g. a full cache reload). Lists groups of 3+ statements.
SELECT NUM_EXECUTIONS AS EXECUTIONS, COUNT(*) AS STATEMENTS,
       LISTAGG(VARCHAR(SUBSTR(STMT_TEXT, 1, 60), 60), ' | ') WITHIN GROUP (ORDER BY STMT_TEXT) AS EXAMPLES
FROM (SELECT NUM_EXECUTIONS, VARCHAR(SUBSTR(STMT_TEXT, 1, 60), 60) AS STMT_TEXT
      FROM TABLE(MON_GET_PKG_CACHE_STMT(NULL, NULL, NULL, -2)) WHERE NUM_EXECUTIONS >= 100) X
GROUP BY NUM_EXECUTIONS HAVING COUNT(*) >= 3
ORDER BY EXECUTIONS DESC
FETCH FIRST 30 ROWS ONLY;

-- @block text-search
SELECT NUM_EXECUTIONS AS EXECUTIONS, DEC(TOTAL_CPU_TIME / 1e6, 12, 1) AS CPU_S, HEX(EXECUTABLE_ID) AS EXECUTABLE_ID,
       VARCHAR(SUBSTR(STMT_TEXT, 1, 200), 200) AS QUERY_TEXT
FROM TABLE(MON_GET_PKG_CACHE_STMT(NULL, NULL, NULL, -2))
WHERE STMT_TEXT LIKE '%TABLE_OR_SNIPPET%'   -- <-- snippet (case-sensitive)
ORDER BY NUM_EXECUTIONS DESC FETCH FIRST 20 ROWS ONLY;

-- @block lock-escalation-tables
-- Tables with the most lock waits, escalations and full scans (cumulative since database activation).
SELECT RTRIM(TABSCHEMA) || '.' || RTRIM(TABNAME) AS TABLE_NAME, LOCK_WAITS, LOCK_WAIT_TIME / 1000 AS LOCK_WAIT_S,
       LOCK_ESCALS AS ESCALATIONS, TABLE_SCANS AS SCANS, ROWS_READ,
       ROWS_INSERTED + ROWS_UPDATED + ROWS_DELETED AS WRITES
FROM TABLE(MON_GET_TABLE(NULL, NULL, -2))
WHERE LOCK_WAITS > 0 OR LOCK_ESCALS > 0 OR TABLE_SCANS > 0
ORDER BY LOCK_WAIT_TIME DESC, TABLE_SCANS DESC
FETCH FIRST 30 ROWS ONLY;

-- @block suggested-indexes
-- DB2 does not suggest indexes without the Design Advisor (db2advis). Proxy: large tables fully
-- scanned many times; confirm with db2advis or EXPLAIN on the statement from the costly-queries block.
SELECT RTRIM(T.TABSCHEMA) || '.' || RTRIM(T.TABNAME) AS TABLE_NAME, T.TABLE_SCANS AS SCANS,
       T.ROWS_READ / NULLIF(T.TABLE_SCANS, 0) AS ROWS_PER_SCAN, C.CARD AS TABLE_ROWS
FROM TABLE(MON_GET_TABLE(NULL, NULL, -2)) T
JOIN SYSCAT.TABLES C ON C.TABSCHEMA = T.TABSCHEMA AND C.TABNAME = T.TABNAME
WHERE T.TABLE_SCANS > 100 AND C.CARD > 10000
ORDER BY T.TABLE_SCANS * C.CARD DESC
FETCH FIRST 20 ROWS ONLY;

-- @block jobs-and-backup
-- Administrative task scheduler tasks (ADMIN_TASK) and the latest backups from the history.
SELECT 'task' AS KIND, NAME, VARCHAR(SCHEDULE, 40) AS DETAIL, CAST(NULL AS TIMESTAMP) AS EVENT_TIME, CAST(NULL AS VARCHAR(10)) AS OUTCOME
FROM SYSTOOLS.ADMIN_TASK_LIST
UNION ALL
SELECT 'backup', OPERATIONTYPE, VARCHAR(COMMENT, 40), TIMESTAMP(START_TIME), VARCHAR(SQLCODE)
FROM SYSIBMADM.DB_HISTORY
WHERE OPERATION = 'B' AND START_TIME >= VARCHAR_FORMAT(CURRENT TIMESTAMP - 7 DAYS, 'YYYYMMDDHH24MISS')   -- <-- days
ORDER BY EVENT_TIME DESC NULLS LAST;

-- @block transaction-log
SELECT CURRENT SERVER AS DATABASE_NAME, L.LOG_UTILIZATION_PERCENT AS USED_PCT, L.TOTAL_LOG_USED_KB / 1024 AS USED_MB,
       L.TOTAL_LOG_AVAILABLE_KB / 1024 AS AVAILABLE_MB, L.TOTAL_LOG_USED_TOP_KB / 1024 AS PEAK_MB,
       (SELECT MAX(TIMESTAMP(START_TIME)) FROM SYSIBMADM.DB_HISTORY WHERE OPERATION = 'X') AS LAST_LOG_ARCHIVE
FROM SYSIBMADM.MON_TRANSACTION_LOG_UTILIZATION L;

-- @block configuration
SELECT RTRIM(NAME) AS SETTING, RTRIM(VALUE) AS "VALUE" FROM SYSIBMADM.DBCFG
WHERE NAME IN ('locktimeout', 'cur_commit', 'dlchktime', 'maxlocks', 'locklist', 'mon_req_metrics', 'mon_act_metrics',
               'mon_obj_metrics', 'mon_deadlock', 'mon_lockwait', 'mon_lw_thresh', 'mon_locktimeout', 'auto_runstats', 'logfilsiz', 'logprimary', 'logsecond')
ORDER BY NAME;
