-- =====================================================================================
-- Historical counter collection - DB2 LUW 11.5 (DB2 has no equivalent of the Query Store)
-- Every N minutes, stores the same snapshot as counters.sql (KEY, METRIC, VAL) with the
-- collection time. hourly-series.sql computes the hourly differences in the time,series,value format.
--
-- Requirements: administrative task scheduler enabled (db2set DB2_ATS_ENABLE=YES and the
-- SYSTOOLSPACE tablespace) and a user with DBADM to create the schema and schedule the task.
-- Fill it in with scripts/fill-template.sh and run it with the @ delimiter:
--   scripts/fill-template.sh scripts/sql/db2/03-historical-collection.sql DATABASE=MYDB HIST_SCHEMA=MONITOR \
--       INTERVAL_MIN=15 RETENTION_DAYS=30 > /tmp/03.sql
--   db2 -td@ -vf /tmp/03.sql
-- Cost: a few hundred rows per collection (top 200 statements + top 300 tables + database).
-- =====================================================================================

CONNECT TO {{DATABASE}}@

CREATE TABLE {{HIST_SCHEMA}}.COUNTER_HISTORY (
    COLLECTED_AT TIMESTAMP NOT NULL,
    COUNTER_KEY  VARCHAR(300) NOT NULL,
    METRIC       VARCHAR(40) NOT NULL,
    COUNTER_VALUE DOUBLE
) ORGANIZE BY ROW@
CREATE INDEX {{HIST_SCHEMA}}.IX_COUNTER_HISTORY_01 ON {{HIST_SCHEMA}}.COUNTER_HISTORY (METRIC, COUNTER_KEY, COLLECTED_AT)@

CREATE OR REPLACE PROCEDURE {{HIST_SCHEMA}}.COLLECT_COUNTERS ()
LANGUAGE SQL
BEGIN
    DECLARE V_NOW TIMESTAMP;
    SET V_NOW = CURRENT TIMESTAMP;

    INSERT INTO {{HIST_SCHEMA}}.COUNTER_HISTORY (COLLECTED_AT, COUNTER_KEY, METRIC, COUNTER_VALUE)
    SELECT V_NOW, 'database|' || RTRIM(CURRENT SERVER), X.METRIC, X.VAL
    FROM TABLE(MON_GET_DATABASE(-2)) D,
         LATERAL (VALUES ('executions', DOUBLE(D.SELECT_SQL_STMTS + D.UID_SQL_STMTS)), ('cpu_us', DOUBLE(D.TOTAL_CPU_TIME)),
                         ('reads', DOUBLE(D.ROWS_READ)), ('commits', DOUBLE(D.TOTAL_APP_COMMITS)),
                         ('deadlocks', DOUBLE(D.DEADLOCKS)), ('lock_timeouts', DOUBLE(D.LOCK_TIMEOUTS))) AS X(METRIC, VAL)
    UNION ALL
    SELECT V_NOW, 'wait|' || X.WAIT_TYPE, 'wait_ms', X.VAL
    FROM TABLE(MON_GET_DATABASE(-2)) D,
         LATERAL (VALUES ('LOCK', DOUBLE(D.LOCK_WAIT_TIME)), ('LOG_DISK', DOUBLE(D.LOG_DISK_WAIT_TIME)),
                         ('POOL_READ', DOUBLE(D.POOL_READ_TIME)), ('TCPIP_SEND', DOUBLE(D.TCPIP_SEND_WAIT_TIME)),
                         ('TOTAL', DOUBLE(D.TOTAL_WAIT_TIME))) AS X(WAIT_TYPE, VAL)
    UNION ALL
    SELECT V_NOW, 'query|' || HEX(S.EXECUTABLE_ID), X.METRIC, X.VAL
    FROM (SELECT EXECUTABLE_ID, NUM_EXECUTIONS, TOTAL_CPU_TIME, ROWS_READ, LOCK_WAIT_TIME
          FROM TABLE(MON_GET_PKG_CACHE_STMT(NULL, NULL, NULL, -2))
          ORDER BY TOTAL_CPU_TIME DESC FETCH FIRST 200 ROWS ONLY) S,
         LATERAL (VALUES ('executions', DOUBLE(S.NUM_EXECUTIONS)), ('cpu_us', DOUBLE(S.TOTAL_CPU_TIME)),
                         ('reads', DOUBLE(S.ROWS_READ)), ('lock_wait_ms', DOUBLE(S.LOCK_WAIT_TIME))) AS X(METRIC, VAL)
    UNION ALL
    SELECT V_NOW, 'table|' || RTRIM(T.TABSCHEMA) || '.' || RTRIM(T.TABNAME), X.METRIC, X.VAL
    FROM (SELECT TABSCHEMA, TABNAME, LOCK_WAIT_TIME, TABLE_SCANS, ROWS_INSERTED + ROWS_UPDATED + ROWS_DELETED AS WRITES
          FROM TABLE(MON_GET_TABLE(NULL, NULL, -2))
          WHERE TABLE_SCANS > 0 OR LOCK_WAIT_TIME > 0
          ORDER BY TABLE_SCANS DESC FETCH FIRST 300 ROWS ONLY) T,
         LATERAL (VALUES ('lock_wait_ms', DOUBLE(T.LOCK_WAIT_TIME)), ('scans', DOUBLE(T.TABLE_SCANS)),
                         ('writes', DOUBLE(T.WRITES))) AS X(METRIC, VAL);

    DELETE FROM {{HIST_SCHEMA}}.COUNTER_HISTORY WHERE COLLECTED_AT < V_NOW - {{RETENTION_DAYS}} DAYS;
    COMMIT;
END@

CALL SYSPROC.ADMIN_TASK_ADD('DIAGNOSTICS_COUNTER_COLLECTION', NULL, NULL, NULL, '*/{{INTERVAL_MIN}} * * * *',
                            '{{HIST_SCHEMA}}', 'COLLECT_COUNTERS', NULL, NULL, 'Counter collection for performance diagnostics')@

-- First collection right away, to validate
CALL {{HIST_SCHEMA}}.COLLECT_COUNTERS()@

CONNECT RESET@

-- Rollback:
--   CALL SYSPROC.ADMIN_TASK_REMOVE('DIAGNOSTICS_COUNTER_COLLECTION', NULL)@
--   DROP PROCEDURE {{HIST_SCHEMA}}.COLLECT_COUNTERS@
--   DROP TABLE {{HIST_SCHEMA}}.COUNTER_HISTORY@
