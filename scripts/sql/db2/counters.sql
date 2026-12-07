-- Snapshot of cumulative counters in the common KEY,METRIC,VALUE format (same format as
-- scripts/sql/sqlserver/counters.sql). Run it twice with an interval and pass both CSVs
-- to scripts/rates.sh. Keys: meta|sample, database|<name>, snapshot|<name>, wait|<type>, query|<executable_id>, table|<name>.
-- meta|sample,epoch is the sample time on the database clock: rates.sh uses it when the interval is not given.
-- With mon_req_metrics = NONE the database| and wait| metrics are zero (except cpu_us and a few waits):
-- read the volume from the snapshot| keys (SYSIBMADM.SNAPDB, independent of that parameter). The query metrics
-- (package cache) depend on mon_act_metrics.
SELECT 'meta|sample' AS "KEY", 'epoch' AS METRIC,
       DOUBLE(BIGINT(DAYS(CURRENT TIMESTAMP - CURRENT TIMEZONE) - DAYS('1970-01-01')) * 86400
              + MIDNIGHT_SECONDS(CURRENT TIMESTAMP - CURRENT TIMEZONE)) AS "VALUE"
FROM SYSIBM.SYSDUMMY1
UNION ALL
SELECT 'snapshot|' || RTRIM(CURRENT SERVER), X.METRIC, X.VAL
FROM SYSIBMADM.SNAPDB S,
     LATERAL (VALUES ('commits', DOUBLE(S.COMMIT_SQL_STMTS)), ('selects', DOUBLE(S.SELECT_SQL_STMTS)),
                     ('writes_stmts', DOUBLE(S.UID_SQL_STMTS)), ('reads', DOUBLE(S.ROWS_READ)),
                     ('lock_waits', DOUBLE(S.LOCK_WAITS)), ('lock_wait_ms', DOUBLE(S.LOCK_WAIT_TIME)),
                     ('deadlocks', DOUBLE(S.DEADLOCKS)), ('lock_timeouts', DOUBLE(S.LOCK_TIMEOUTS)),
                     ('escalations', DOUBLE(S.LOCK_ESCALS)), ('pkg_cache_inserts', DOUBLE(S.PKG_CACHE_INSERTS)),
                     ('pkg_cache_lookups', DOUBLE(S.PKG_CACHE_LOOKUPS))) AS X(METRIC, VAL)
UNION ALL
SELECT 'database|' || RTRIM(CURRENT SERVER) AS "KEY", X.METRIC, X.VAL AS "VALUE"
FROM TABLE(MON_GET_DATABASE(-2)) D,
     LATERAL (VALUES ('executions', DOUBLE(D.SELECT_SQL_STMTS + D.UID_SQL_STMTS)), ('cpu_us', DOUBLE(D.TOTAL_CPU_TIME)),
                     ('reads', DOUBLE(D.ROWS_READ)), ('commits', DOUBLE(D.TOTAL_APP_COMMITS)),
                     ('deadlocks', DOUBLE(D.DEADLOCKS)), ('lock_timeouts', DOUBLE(D.LOCK_TIMEOUTS))) AS X(METRIC, VAL)
UNION ALL
SELECT 'wait|' || X.WAIT_TYPE, 'wait_ms', X.VAL
FROM TABLE(MON_GET_DATABASE(-2)) D,
     LATERAL (VALUES ('LOCK', DOUBLE(D.LOCK_WAIT_TIME)), ('LOG_DISK', DOUBLE(D.LOG_DISK_WAIT_TIME)),
                     ('POOL_READ', DOUBLE(D.POOL_READ_TIME)), ('CLIENT_IDLE', DOUBLE(D.CLIENT_IDLE_WAIT_TIME)),
                     ('TCPIP_SEND', DOUBLE(D.TCPIP_SEND_WAIT_TIME)), ('TOTAL', DOUBLE(D.TOTAL_WAIT_TIME))) AS X(WAIT_TYPE, VAL)
UNION ALL
SELECT 'query|' || HEX(S.EXECUTABLE_ID), X.METRIC, X.VAL
FROM (SELECT EXECUTABLE_ID, NUM_EXECUTIONS, TOTAL_CPU_TIME, ROWS_READ, LOCK_WAIT_TIME
      FROM TABLE(MON_GET_PKG_CACHE_STMT(NULL, NULL, NULL, -2))
      ORDER BY TOTAL_CPU_TIME DESC FETCH FIRST 200 ROWS ONLY) S,
     LATERAL (VALUES ('executions', DOUBLE(S.NUM_EXECUTIONS)), ('cpu_us', DOUBLE(S.TOTAL_CPU_TIME)),
                     ('reads', DOUBLE(S.ROWS_READ)), ('lock_wait_ms', DOUBLE(S.LOCK_WAIT_TIME))) AS X(METRIC, VAL)
UNION ALL
SELECT 'table|' || RTRIM(T.TABSCHEMA) || '.' || RTRIM(T.TABNAME), X.METRIC, X.VAL
FROM (SELECT TABSCHEMA, TABNAME, LOCK_WAIT_TIME, TABLE_SCANS, ROWS_INSERTED + ROWS_UPDATED + ROWS_DELETED AS WRITES
      FROM TABLE(MON_GET_TABLE(NULL, NULL, -2))
      WHERE TABLE_SCANS > 0 OR LOCK_WAIT_TIME > 0
      ORDER BY TABLE_SCANS DESC FETCH FIRST 300 ROWS ONLY) T,
     LATERAL (VALUES ('lock_wait_ms', DOUBLE(T.LOCK_WAIT_TIME)), ('scans', DOUBLE(T.TABLE_SCANS)),
                     ('writes', DOUBLE(T.WRITES))) AS X(METRIC, VAL);
