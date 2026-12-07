-- =====================================================================================
-- Monitoring access (read-only) for performance diagnostics - DB2 LUW 11.5
-- In DB2 the user lives in the operating system/LDAP; this script only grants access.
-- Fill it in with scripts/fill-template.sh:
--   scripts/fill-template.sh scripts/sql/db2/01-monitor-user.sql DATABASE=MYDB AUTHID=MONITOR SYSMON_GROUP=dbmon \
--       EVMON_SCHEMA=IBM_RTMON > /tmp/01.sql
--   db2 -tvf /tmp/01.sql          (as instance owner or SECADM)
--
-- Validated against a user that had CONNECT + SYSMON (through a group): with that, every
-- MON_GET_* function and SYSIBMADM.MON_* view works; only SELECT on the lock event monitor
-- tables was missing.
-- =====================================================================================

CONNECT TO {{DATABASE}};

-- 1. Connect to the database (no data access)
GRANT CONNECT ON DATABASE TO USER {{AUTHID}};

-- 2. SYSMON authority (recommended): grants MON_GET_*, SYSIBMADM.MON_*, db2pd and snapshots, with
--    no data access. It is instance-level: the DBA puts the user in an OS group and sets
--      db2 update dbm cfg using SYSMON_GROUP {{SYSMON_GROUP}}
--    (requires db2stop/db2start of the instance; schedule it).
--
--    Alternative without a restart, on this database only: EXECUTE on the monitoring functions used by the skill.
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_DATABASE TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_CONNECTION TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_UNIT_OF_WORK TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_ACTIVITY TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_PKG_CACHE_STMT TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_TABLE TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_INDEX TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_LOCKS TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_APPL_LOCKWAIT TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_TRANSACTION_LOG TO USER {{AUTHID}};
-- GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_BUFFERPOOL TO USER {{AUTHID}};
-- GRANT SELECT ON SYSIBMADM.MON_LOCKWAITS TO USER {{AUTHID}};
-- GRANT SELECT ON SYSIBMADM.MON_CURRENT_SQL TO USER {{AUTHID}};
-- GRANT SELECT ON SYSIBMADM.MON_TRANSACTION_LOG_UTILIZATION TO USER {{AUTHID}};
-- GRANT SELECT ON SYSIBMADM.DBCFG TO USER {{AUTHID}};
-- GRANT SELECT ON SYSIBMADM.DB_HISTORY TO USER {{AUTHID}};

-- 3. Read access to the lock event monitor tables (deadlocks, timeouts, long waits).
--    Adjust the names if the monitor writes to other tables (SELECT * FROM SYSCAT.EVENTTABLES).
GRANT SELECT ON {{EVMON_SCHEMA}}.LOCK_EVENT TO USER {{AUTHID}};
GRANT SELECT ON {{EVMON_SCHEMA}}.LOCK_PARTICIPANTS TO USER {{AUTHID}};
GRANT SELECT ON {{EVMON_SCHEMA}}.LOCK_PARTICIPANT_ACTIVITIES TO USER {{AUTHID}};

-- 4. Read access to the history collected by 03-historical-collection.sql (if installed)
-- GRANT SELECT ON {{HIST_SCHEMA}}.COUNTER_HISTORY TO USER {{AUTHID}};

CONNECT RESET;

-- Rollback:
--   REVOKE CONNECT ON DATABASE FROM USER {{AUTHID}};
--   REVOKE SELECT ON {{EVMON_SCHEMA}}.LOCK_EVENT FROM USER {{AUTHID}};  (same for the others)
