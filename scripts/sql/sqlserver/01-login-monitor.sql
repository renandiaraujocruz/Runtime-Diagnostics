/* =====================================================================================
   Monitoring login (read-only) for performance diagnostics - SQL Server
   Run as sysadmin. Tested on SQL Server 2019/2022 (Standard and Enterprise).

   Parameters (SQLCMD mode in SSMS: Query > SQLCMD Mode, or sqlcmd -v):
     LOGIN_NAME  name of the login to create                (e.g. monitor)
     PASSWORD    strong password, given at execution time   (never store it in the file)
     DATABASES   application databases, comma separated     (e.g. APP1,APP2)

   Example:
     sqlcmd -S server,port -E -i 01-login-monitor.sql -v LOGIN_NAME="monitor" PASSWORD="..." DATABASES="APP1"

   What each permission grants:
     VIEW SERVER PERFORMANCE STATE  DMVs for sessions, waits, locks, plan cache and reading
                                    Extended Events files (on 2019 use VIEW SERVER STATE)
     VIEW ANY DEFINITION            text of procedures/indexes to understand the plans
     VIEW DATABASE PERFORMANCE STATE (per database) Query Store, index and operational statistics
     msdb: SQLAgentReaderRole       job history (maintenance, backup)
     msdb: SELECT backupset         date of the last log/full backup
   No permission allows reading or changing data in the application tables.
   ===================================================================================== */
:on error exit
SET NOCOUNT ON;

DECLARE @login sysname = N'$(LOGIN_NAME)';
DECLARE @databases nvarchar(max) = N'$(DATABASES)';
DECLARE @sql nvarchar(max);
DECLARE @version int = CAST(SERVERPROPERTY('ProductMajorVersion') AS int);

IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = @login)
BEGIN
    SET @sql = N'CREATE LOGIN ' + QUOTENAME(@login) + N' WITH PASSWORD = N''$(PASSWORD)'', CHECK_POLICY = ON, DEFAULT_DATABASE = master;';
    EXEC (@sql);
END

-- Server permissions
IF @version >= 16
    SET @sql = N'GRANT VIEW SERVER PERFORMANCE STATE TO ' + QUOTENAME(@login) + N';';
ELSE
    SET @sql = N'GRANT VIEW SERVER STATE TO ' + QUOTENAME(@login) + N';';
EXEC (@sql);
SET @sql = N'GRANT VIEW ANY DEFINITION TO ' + QUOTENAME(@login) + N';';
EXEC (@sql);

-- msdb: jobs and backups
SET @sql = N'USE msdb;
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = @u) EXEC (N''CREATE USER '' + @q + N'' FOR LOGIN '' + @q);
EXEC sp_addrolemember N''SQLAgentReaderRole'', @u;
EXEC (N''GRANT SELECT ON dbo.backupset TO '' + @q);';
EXEC sp_executesql @sql, N'@u sysname, @q nvarchar(300)', @login, QUOTENAME(@login);

-- Application databases
DECLARE @db sysname;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@databases, N',') WHERE LTRIM(RTRIM(value)) <> N'';
OPEN c;
FETCH NEXT FROM c INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF DB_ID(@db) IS NULL
        RAISERROR(N'Database %s does not exist; skipped.', 10, 1, @db) WITH NOWAIT;
    ELSE
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = @u) EXEC (N''CREATE USER '' + @q + N'' FOR LOGIN '' + @q);
EXEC (N''GRANT ' + CASE WHEN @version >= 16 THEN N'VIEW DATABASE PERFORMANCE STATE' ELSE N'VIEW DATABASE STATE' END + N' TO '' + @q);';
        EXEC sp_executesql @sql, N'@u sysname, @q nvarchar(300)', @login, QUOTENAME(@login);
        RAISERROR(N'Permissions granted on %s.', 10, 1, @db) WITH NOWAIT;
    END
    FETCH NEXT FROM c INTO @db;
END
CLOSE c; DEALLOCATE c;

-- Optional: sp_WhoIsActive history table, if there is one (adjust database/table)
-- USE <DBA_DATABASE>; CREATE USER [$(LOGIN_NAME)] FOR LOGIN [$(LOGIN_NAME)]; GRANT SELECT ON dbo.<WHOISACTIVE_TABLE> TO [$(LOGIN_NAME)];

PRINT N'Done. Validate with references/sqlserver.md > "Check access".';
