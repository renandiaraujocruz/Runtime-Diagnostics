<#
.SYNOPSIS
    Adds, lists and removes database connections of the runtime-diagnostics skill on Windows (equivalent of connection.sh).

.DESCRIPTION
    Each connection becomes an MCP server "db-<name>" (prefix from RUNTIME_DIAGNOSTICS_MCP_PREFIX) registered in
    Claude Code, VS Code (GitHub Copilot) and Copilot CLI. Any number of connections of each type.
    The password is read without echo (or from CONNECTION_PASSWORD) and stored only in the connection file, under
    %USERPROFILE%\.config\runtime-diagnostics\connections, accessible to the user only. The MCP configuration
    keeps the file path, never the password. Host/port: the address this machine reaches (may be a tunnel on
    localhost).
    Writes: dbhub (SQL Server) is configured read-only. The JDBC MCP (DB2) exposes write_query and create_table:
    this script denies them in Claude Code and leaves them out of Copilot CLI; in VS Code, untick them in the chat
    tools. The real protection is a monitoring user without write permission (templates in scripts\sql\<db>\01-*.sql).
    The JDBC MCP comes from Maven Central (MCP_JDBC, default io.quarkiverse.mcp.servers:mcp-server-jdbc:1.0.0.CR4);
    the first run downloads dependencies and may take a few minutes. MCP_JDBC also accepts the path of a local
    mcp-server-jdbc.jar.

.EXAMPLE
    .\connection.ps1 add -Type db2 -Name app-prod -Server db2.example -Port 50001 -Database DB1 -User MONITOR
.EXAMPLE
    .\connection.ps1 list
.EXAMPLE
    .\connection.ps1 remove -Name app-prod
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)] [ValidateSet('add', 'list', 'remove')] [string]$Action,
    [ValidateSet('sqlserver', 'db2')] [string]$Type,
    [ValidatePattern('^[a-z0-9][a-z0-9-]*$')] [string]$Name,
    [string]$Server,
    [int]$Port,
    [string]$Database,
    [string]$User,
    [ValidateSet('disable', 'require')] [string]$Ssl = 'disable',
    [string]$Db2Driver = '11.5.9.0'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\mcp\common.ps1')
$DbhubVersion = if ($env:DBHUB_VERSION) { $env:DBHUB_VERSION } else { '2.0.0' }
$McpJdbc = if ($env:MCP_JDBC) { $env:MCP_JDBC } else { 'io.quarkiverse.mcp.servers:mcp-server-jdbc:1.0.0.CR4' }

function Write-Protected([string]$file, [string]$text) {
    New-Item -ItemType File -Force $file | Out-Null
    Protect-File $file                             # protect before writing the password
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding $false))
}

switch ($Action) {
    'add' {
        foreach ($p in 'Type', 'Name', 'Server', 'Port', 'Database', 'User') {
            if (-not $PSBoundParameters.ContainsKey($p)) { throw "-$p is required" }
        }
        $password = $env:CONNECTION_PASSWORD
        if (-not $password) {
            $secure = Read-Host -AsSecureString "Password for $User at ${Server}:$Port/$Database"
            $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
        }
        if (-not $password) { throw 'empty password' }
        New-Item -ItemType Directory -Force $ConnectionsDir | Out-Null

        if ($Type -eq 'sqlserver') {
            $file = Join-Path $ConnectionsDir "$Name.toml"
            $esc = $password.Replace('\', '\\').Replace('"', '\"')
            $toml = @"
# Connection "$Name" of the runtime-diagnostics skill (dbhub). Read-only.
[[sources]]
id = "$Name"
type = "sqlserver"
host = "$Server"
port = $Port
database = "$Database"
user = "$User"
password = "$esc"
sslmode = "$Ssl"

[[tools]]
name = "execute_sql"
source = "$Name"
readonly = true
"@
            Write-Protected $file $toml
            $spec = New-CommandSpec 'npx' @('-y', "@bytebase/dbhub@$DbhubVersion", '--transport', 'stdio', '--config', $file)
        } else {
            $file = Join-Path $ConnectionsDir "$Name.properties"
            $props = "# Connection `"$Name`" of the runtime-diagnostics skill (JDBC MCP). Read-only.`njdbc.url=jdbc:db2://${Server}:$Port/$Database`njdbc.user=$User`njdbc.password=$($password.Replace('\', '\\'))`n"
            Write-Protected $file $props
            $jdbc = if (Test-Path $McpJdbc) { (Resolve-Path $McpJdbc).Path } else { $McpJdbc }
            $spec = New-CommandSpec 'jbang' @('--quiet', '--java', '17+', '--deps', "com.ibm.db2:jcc:$Db2Driver", $jdbc)
            $spec.env = [ordered]@{ QUARKUS_CONFIG_LOCATIONS = 'file:///' + $file.Replace('\', '/'); MCP_TIMEOUT = '60000' }
        }
        Remove-Variable password, esc -ErrorAction SilentlyContinue
        if ($Type -eq 'db2') {
            Register-Mcp "$McpPrefix$Name" $spec -Allowed 'read_query', 'list_tables', 'describe_table', 'database_info' -Blocked 'write_query', 'create_table'
        } else { Register-Mcp "$McpPrefix$Name" $spec }
        Write-Host "Connection $Name ($Type) saved to $file. Restart the client and validate with the check-access block."
    }
    'list' {
        if (-not (Test-Path $ConnectionsDir)) { 'no connection registered'; return }
        Get-ChildItem $ConnectionsDir -File | Where-Object Extension -in '.toml', '.properties' | ForEach-Object {
            $t = Get-Content $_.FullName
            if ($_.Extension -eq '.toml') {
                $v = @{}; $t | Where-Object { $_ -match '^(user|host|port|database) = "?([^"]*)"?$' } | ForEach-Object { $v[$Matches[1]] = $Matches[2] }
                [pscustomobject]@{ MCP = "$McpPrefix$($_.BaseName)"; Type = 'sqlserver'; Target = "$($v.user)@$($v.host):$($v.port)/$($v.database)" }
            } else {
                $u = ($t | Where-Object { $_ -like 'jdbc.user=*' }) -replace '^jdbc.user=', ''
                $h = ($t | Where-Object { $_ -like 'jdbc.url=*' }) -replace '^jdbc.url=jdbc:db2://', ''
                [pscustomobject]@{ MCP = "$McpPrefix$($_.BaseName)"; Type = 'db2'; Target = "$u@$h" }
            }
        } | Format-Table -AutoSize
    }
    'remove' {
        if (-not $Name) { throw '-Name is required' }
        Unregister-Mcp "$McpPrefix$Name"
        foreach ($ext in '.toml', '.properties') { [IO.File]::Delete((Join-Path $ConnectionsDir "$Name$ext")) }
        Write-Host "Connection $Name removed."
    }
}
