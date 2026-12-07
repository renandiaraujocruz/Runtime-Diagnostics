-- =====================================================================================
-- Monitoring settings for diagnostics - DB2 LUW 11.5 (run as DBADM/SQLADM)
-- Fill it in with scripts/fill-template.sh:
--   scripts/fill-template.sh scripts/sql/db2/02-monitoring.sql DATABASE=MYDB EVMON=MON_LOCKS \
--       EVMON_SCHEMA=MONITOR LOCKWAIT_THRESHOLD_US=10000000 \
--       PREV_REQ=NONE PREV_OBJ=BASE PREV_DEADLOCK=WITHOUT_HIST PREV_LOCKTIMEOUT=NONE PREV_LOCKWAIT=NONE PREV_LW_THRESH=5000000 > /tmp/02.sql
--   PREV_*: the CURRENT values (MONITORING_CONFIG column of the check-access block), used by the rollback so it
--   restores what was there instead of factory values. Items already at the target value change nothing.
--   db2 -tvf /tmp/02.sql
-- Each item explains gain and cost; database parameters take effect immediately (no restart).
-- To see the current state: check-access block of scripts/sql/db2/queries.sql.
-- =====================================================================================

CONNECT TO {{DATABASE}};

-- 1. MON_REQ_METRICS = BASE (factory default in DB2 11.5 is BASE)
--    Gain: lock wait times, rows read, deadlocks and CPU per connection, per unit of work
--          and for the database. With NONE, MON_GET_CONNECTION/MON_GET_DATABASE return these
--          values as zero and there is no way to tell which application server waits on locks.
--    Cost: low (in-memory counters already used by most installations).
UPDATE DB CFG FOR {{DATABASE}} USING MON_REQ_METRICS BASE;

-- 2. MON_OBJ_METRICS = BASE (factory default is EXTENDED)
--    Gain: buffer pool, tablespace and per-table lock wait metrics (MON_GET_TABLE).
--    Cost: low.
UPDATE DB CFG FOR {{DATABASE}} USING MON_OBJ_METRICS BASE;

-- 3. Lock event history
--    MON_DEADLOCK HISTORY: the deadlock event carries the statements run by the transaction,
--      not just the last one (that is what shows the sequence that led to the deadlock).
--    MON_LOCKTIMEOUT HISTORY and MON_LOCKWAIT HISTORY with MON_LW_THRESH in microseconds: records
--      lock waits above the threshold (e.g. 10 s = 10000000), the equivalent of SQL Server's
--      blocked process report.
--    Cost: only produces events when there is a problem; needs the event monitor active (item 4).
UPDATE DB CFG FOR {{DATABASE}} USING MON_DEADLOCK HISTORY MON_LOCKTIMEOUT HISTORY MON_LOCKWAIT HISTORY MON_LW_THRESH {{LOCKWAIT_THRESHOLD_US}};

-- 4. Lock event monitor writing to tables
--    If one already exists (SELECT EVMONNAME, EVENT_MON_STATE(EVMONNAME) FROM SYSCAT.EVENTMONITORS),
--    just activate it and make it AUTOSTART; otherwise, create it:
CREATE EVENT MONITOR {{EVMON}} FOR LOCKING
    WRITE TO TABLE
        LOCK (TABLE {{EVMON_SCHEMA}}.LOCK_EVENT),
        LOCK_PARTICIPANTS (TABLE {{EVMON_SCHEMA}}.LOCK_PARTICIPANTS),
        LOCK_PARTICIPANT_ACTIVITIES (TABLE {{EVMON_SCHEMA}}.LOCK_PARTICIPANT_ACTIVITIES),
        LOCK_ACTIVITY_VALUES (TABLE {{EVMON_SCHEMA}}.LOCK_ACTIVITY_VALUES),
        CONTROL (TABLE {{EVMON_SCHEMA}}.LOCK_CONTROL)
    AUTOSTART;
SET EVENT MONITOR {{EVMON}} STATE 1;
--    Cost: the tables grow only with events; schedule a cleanup (e.g. DELETE events older than
--    30 days) along with database maintenance.

-- 5. Recommendations that depend on a DBA decision (commented out)
--    LOCKTIMEOUT (default -1 = wait forever)
--      Gain: a stuck transaction no longer holds a whole queue; the application gets an error
--            (SQLCODE -911 RC 68) and can retry.
--      Cost: legitimate long transactions may be cancelled; match the value with the application
--            server's transaction timeout.
-- UPDATE DB CFG FOR {{DATABASE}} USING LOCKTIMEOUT 60;
--    CUR_COMMIT ON (currently committed): CS reads do not wait for writes; already the default on new databases.

CONNECT RESET;

-- Rollback:
--   SET EVENT MONITOR {{EVMON}} STATE 0; DROP EVENT MONITOR {{EVMON}};
--   UPDATE DB CFG FOR {{DATABASE}} USING MON_REQ_METRICS {{PREV_REQ}} MON_OBJ_METRICS {{PREV_OBJ}} MON_DEADLOCK {{PREV_DEADLOCK}}
--       MON_LOCKTIMEOUT {{PREV_LOCKTIMEOUT}} MON_LOCKWAIT {{PREV_LOCKWAIT}} MON_LW_THRESH {{PREV_LW_THRESH}};
--   (the event monitor: only if this script created it)
