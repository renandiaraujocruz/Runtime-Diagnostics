/* =====================================================================================
   Collection for diagnostics - SQL Server (Query Store + Extended Events + settings)
   Run as sysadmin, once. Each block explains the gain and the cost for the DBA.

   Parameters (SQLCMD mode):
     DATABASE           application database for the Query Store     (e.g. APP1)
     BLOCKING_THRESHOLD seconds before a blocked_process_report       (suggested default: 10)
     DATABASE_ID        database_id of DATABASE (SELECT DB_ID('APP1')) to filter errors
   ===================================================================================== */
:on error exit

/* 1. Query Store -------------------------------------------------------------------------
   Gain: per-query history (plan, duration, CPU, reads, waits by category).
         Without it there is no "before and after" and no way to find yesterday's costly query.
         Default for new databases since SQL Server 2022.
   Cost: little CPU and up to MAX_STORAGE_SIZE_MB inside the database itself. */
ALTER DATABASE [$(DATABASE)] SET QUERY_STORE = ON
    (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO,
     MAX_STORAGE_SIZE_MB = 2048, INTERVAL_LENGTH_MINUTES = 60,
     WAIT_STATS_CAPTURE_MODE = ON, STALE_QUERY_THRESHOLD_DAYS = 30);
GO

/* 2. Blocked process report ------------------------------------------------------------
   Gain: records who blocks whom whenever a wait exceeds the threshold (the DMV only shows the
         current instant). Factory default: 0 = off.
   Cost: negligible; the volume grows if another database has sessions stuck for hours (filter it
         in the event session below). */
EXEC sp_configure 'show advanced options', 1; RECONFIGURE;
EXEC sp_configure 'blocked process threshold (s)', $(BLOCKING_THRESHOLD); RECONFIGURE;
GO

/* 3. Event session: blocking and deadlocks -----------------------------------------------
   Gain: keeps blocking reports and deadlocks in a file; system_health also keeps deadlocks,
         but rotates quickly and has no blocking.
   Cost: up to 1 GB on disk (10 circular files of 100 MB).
   To exclude a noisy database: WHERE ([database_name] <> N'OTHER') on blocked_process_report. */
IF NOT EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = 'monitor_blocking')
    CREATE EVENT SESSION [monitor_blocking] ON SERVER
    ADD EVENT sqlserver.blocked_process_report,
    ADD EVENT sqlserver.xml_deadlock_report
    ADD TARGET package0.event_file (SET filename = N'monitor_blocking.xel', max_file_size = 100, max_rollover_files = 10)
    WITH (STARTUP_STATE = ON, MAX_DISPATCH_LATENCY = 30 SECONDS);
GO
IF NOT EXISTS (SELECT 1 FROM sys.dm_xe_sessions WHERE name = 'monitor_blocking')
    ALTER EVENT SESSION [monitor_blocking] ON SERVER STATE = START;
GO

/* 4. Event session: errors of the application database -----------------------------------
   Gain: counts errors by number (e.g. key violation on INSERT), which the Query Store does not show.
   Cost: a few KB of memory (histogram + last 200 events). */
IF NOT EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = 'monitor_app_errors')
    CREATE EVENT SESSION [monitor_app_errors] ON SERVER
    ADD EVENT sqlserver.error_reported (
        ACTION (sqlserver.client_hostname, sqlserver.sql_text)
        WHERE ([sqlserver].[database_id] = ($(DATABASE_ID)) AND [severity] >= (11)))
    ADD TARGET package0.histogram (SET filtering_event_name = N'sqlserver.error_reported', source = N'error_number', source_type = (0)),
    ADD TARGET package0.ring_buffer (SET max_events_limit = (200))
    WITH (STARTUP_STATE = ON);
GO
IF NOT EXISTS (SELECT 1 FROM sys.dm_xe_sessions WHERE name = 'monitor_app_errors')
    ALTER EVENT SESSION [monitor_app_errors] ON SERVER STATE = START;
GO

/* 5. Recommendations that depend on a DBA decision (commented out) -----------------------
   cost threshold for parallelism = 50 (default 5, a value from the 1990s)
     Gain: small queries stop using several CPUs; less parallelism waits.
     Cost: medium queries that benefited from parallelism may get slower;
           clears the plan cache once.
   EXEC sp_configure 'cost threshold for parallelism', 50; RECONFIGURE;

   AUTO_UPDATE_STATISTICS_ASYNC (default OFF)
     Gain: the query that triggers a statistics update does not wait for it.
     Cost: that query uses the old statistics once.
   ALTER DATABASE [$(DATABASE)] SET AUTO_UPDATE_STATISTICS_ASYNC ON;

   READ_COMMITTED_SNAPSHOT (default OFF) - only after testing in a staging environment
     Gain: reads do not block writes.
     Cost: larger tempdb (versions) and changes the behavior of code that relies on blocking.
   ALTER DATABASE [$(DATABASE)] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
*/

/* Rollback -------------------------------------------------------------------------------
   ALTER EVENT SESSION [monitor_blocking] ON SERVER STATE = STOP; DROP EVENT SESSION [monitor_blocking] ON SERVER;
   ALTER EVENT SESSION [monitor_app_errors] ON SERVER STATE = STOP; DROP EVENT SESSION [monitor_app_errors] ON SERVER;
   EXEC sp_configure 'blocked process threshold (s)', 0; RECONFIGURE;
   ALTER DATABASE [$(DATABASE)] SET QUERY_STORE = OFF;
*/
