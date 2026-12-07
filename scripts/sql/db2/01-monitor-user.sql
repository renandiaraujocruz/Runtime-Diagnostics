-- =====================================================================================
-- Monitoring access (read-only) for performance diagnostics - DB2 LUW 11.5
-- In DB2 the user lives in the operating system/LDAP; this script only grants access.
-- Fill it in with scripts/fill-template.sh:
--   scripts/fill-template.sh scripts/sql/db2/01-monitor-user.sql DATABASE=MYDB AUTHID=MONITOR SYSMON_GROUP=dbmon \
--       EVMON_SCHEMA=IBM_RTMON > /tmp/01.sql
--   db2 -tvf /tmp/01.sql          (as instance owner or SECADM)
--
-- Real survey (four databases of one instance, same user with CONNECT + SYSMON through a group):
-- the MON_GET_* functions worked only in the database with an explicit GRANT EXECUTE to the group;
-- in the other three they failed with SQL0551N. So item 2 grants EXECUTE explicitly; SYSMON alone is not enough.
-- =====================================================================================

CONNECT TO {{DATABASE}};

-- 1. Connect to the database (no data access)
GRANT CONNECT ON DATABASE TO {{GRANTEE_TYPE}} {{AUTHID}};

-- 2. SYSMON authority (recommended): grants MON_GET_*, SYSIBMADM.MON_*, db2pd and snapshots, with
--    no data access. It is instance-level: the DBA puts the user in an OS group and sets
--      db2 update dbm cfg using SYSMON_GROUP {{SYSMON_GROUP}}
--    (requires db2stop/db2start of the instance; schedule it).
--
--    EXECUTE on the monitoring functions used by the skill, on this database (no restart). Needed even with
--    SYSMON: see the header. Already granted? Check with the check-access block (MON_GET_EXECUTE column).
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_DATABASE TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_CONNECTION TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_UNIT_OF_WORK TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_ACTIVITY TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_PKG_CACHE_STMT TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_TABLE TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_INDEX TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_LOCKS TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_APPL_LOCKWAIT TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_TRANSACTION_LOG TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT EXECUTE ON FUNCTION SYSPROC.MON_GET_BUFFERPOOL TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON SYSIBMADM.MON_LOCKWAITS TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON SYSIBMADM.MON_CURRENT_SQL TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON SYSIBMADM.MON_TRANSACTION_LOG_UTILIZATION TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON SYSIBMADM.DBCFG TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON SYSIBMADM.DB_HISTORY TO {{GRANTEE_TYPE}} {{AUTHID}};

-- 3. Read access to the lock event monitor tables (deadlocks, timeouts, long waits).
--    Adjust the names if the monitor writes to other tables (SELECT * FROM SYSCAT.EVENTTABLES).
--    Skip this item when there is no lock event monitor writing to tables (TARGET_TYPE F = file: no tables to grant).
GRANT SELECT ON {{EVMON_SCHEMA}}.LOCK_EVENT TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON {{EVMON_SCHEMA}}.LOCK_PARTICIPANTS TO {{GRANTEE_TYPE}} {{AUTHID}};
GRANT SELECT ON {{EVMON_SCHEMA}}.LOCK_PARTICIPANT_ACTIVITIES TO {{GRANTEE_TYPE}} {{AUTHID}};

-- 4. Read access to the history collected by 03-historical-collection.sql (if installed)
-- GRANT SELECT ON {{HIST_SCHEMA}}.COUNTER_HISTORY TO {{GRANTEE_TYPE}} {{AUTHID}};

CONNECT RESET;

-- Rollback:
--   REVOKE CONNECT ON DATABASE FROM {{GRANTEE_TYPE}} {{AUTHID}};
--   REVOKE SELECT ON {{EVMON_SCHEMA}}.LOCK_EVENT FROM {{GRANTEE_TYPE}} {{AUTHID}};  (same for the others)
--   REVOKE EXECUTE ON FUNCTION SYSPROC.MON_GET_DATABASE FROM {{GRANTEE_TYPE}} {{AUTHID}};  (same for each function and view of item 2)
