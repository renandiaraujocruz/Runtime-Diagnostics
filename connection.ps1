<#
.SYNOPSIS
    Adds, lists, tests and removes database connections of the runtime-diagnostics skill on Windows
    (equivalent of connection.sh).

.DESCRIPTION
    One connection = one server (or DB2 instance) and one login. Every connection is served by a single MCP
    server, "databases" (name from RUNTIME_DIAGNOSTICS_MCP_NAME), registered in Claude Code and GitHub Copilot
    (VS Code and Copilot CLI, ~/.copilot/mcp-config.json). Its tools take the connection and, optionally, the
    database: SQL Server and PostgreSQL reach every database the login can open; DB2 opens one connection per
    database, so list the instance's databases in -Databases.
    The password is read without echo (or from CONNECTION_PASSWORD) and stored only in the Windows Credential
    Manager (runtime-diagnostics:db:<name>). connections.json keeps host, port, login and databases, never the
    password.
    Read-only: the server only runs single SELECT/WITH/VALUES statements, on a read-only connection, and rolls
    back every call; the real boundary is a login without write permission (scripts\sql\<db>\01-*.sql).

.EXAMPLE
    .\connection.ps1 add -Type sqlserver -Name sales -Server sql.example -Port 1433 -User monitor
.EXAMPLE
    .\connection.ps1 add -Type db2 -Name core -Server db2.internal -Port 50000 -User MONITOR -Databases DB1,DB2
.EXAMPLE
    .\connection.ps1 list
.EXAMPLE
    .\connection.ps1 test -Name core
.EXAMPLE
    .\connection.ps1 remove -Name core
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)] [ValidateSet('add', 'list', 'test', 'remove', 'register')] [string]$Action,
    [ValidateSet('sqlserver', 'db2', 'postgresql')] [string]$Type,
    [ValidatePattern('^[a-z0-9][a-z0-9-]*$')] [string]$Name,
    [string]$Server,
    [int]$Port,
    [string[]]$Databases = @(),    # the first is the default; DB2: every database of the instance to reach
    [string]$User,
    [ValidateSet('disable', 'require', 'verify')] [string]$Ssl = 'disable'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\mcp\common.ps1')

function Register-DbMcp { Register-Mcp $DbMcpName (New-LaunchSpec 'db') }

switch ($Action) {
    'add' {
        foreach ($p in 'Type', 'Name', 'Server', 'Port', 'User') {
            if (-not $PSBoundParameters.ContainsKey($p)) { throw "-$p is required" }
        }
        $Databases = @($Databases | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
        if ($Type -eq 'db2') {
            if (-not $Databases) { throw 'DB2: -Databases is required (every database of the instance you want to reach)' }
            $Databases = @($Databases | ForEach-Object { $_.ToUpperInvariant() })
        }
        $entry = [ordered]@{ type = $Type; host = $Server; port = $Port; user = $User; database = $(if ($Databases) { $Databases[0] } else { '' }); ssl = $Ssl }
        if ($Type -eq 'db2') { $entry.databases = $Databases }

        $password = $env:CONNECTION_PASSWORD
        if (-not $password) {
            $secure = Read-Host -AsSecureString "Password for $User at ${Server}:$Port"
            $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
            try { $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        }
        if (-not $password) { throw 'empty password' }
        Set-RdSecret "db:$Name" $password $User
        Remove-Variable password -ErrorAction SilentlyContinue

        $cfg = Read-Connections
        Set-JsonProperty $cfg 'connections' $Name ([pscustomobject]$entry)
        Write-Json $ConnectionsFile $cfg
        Register-DbMcp
        Write-Host "Connection $Name ($Type) saved; password in the Credential Manager (runtime-diagnostics:db:$Name)."
        Write-Host "Check it with: .\connection.ps1 test -Name $Name   (then restart the AI client)"
    }
    'list' {
        $cfg = Read-Connections
        $names = @($cfg.connections.PSObject.Properties.Name)
        if (-not $names) { 'no connection registered'; return }
        $names | ForEach-Object {
            $c = $cfg.connections.$_
            [pscustomobject]@{
                Connection = $_; Type = $c.type; Target = "$($c.user)@$($c.host):$($c.port)"
                Databases = $(if ($c.PSObject.Properties['databases']) { $c.databases -join ',' } else { "$($c.database) + every database the login opens" })
                Password = $(if (Test-RdSecret "db:$_") { 'Credential Manager' } else { 'MISSING' })
            }
        } | Format-Table -AutoSize
        Write-Host "MCP server: $DbMcpName"
    }
    'test' {
        if (-not $Name) { throw '-Name is required' }
        $c = (Read-Connections).connections.$Name
        if (-not $c) { throw "unknown connection: $Name" }
        $dbs = @(if ($c.PSObject.Properties['databases']) { $c.databases } else { $c.database })
        $probe = switch ($c.type) { 'db2' { 'VALUES CURRENT SERVER' } 'sqlserver' { 'SELECT DB_NAME() AS db, SUSER_NAME() AS login' } default { 'SELECT current_database()' } }
        $lines = @('{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"connection.ps1","version":"1"}}}')
        $i = 1
        foreach ($d in $dbs) { $lines += (@{ jsonrpc = '2.0'; id = $i++; method = 'tools/call'; params = @{ name = 'query'; arguments = @{ connection = $Name; database = "$d"; sql = $probe } } } | ConvertTo-Json -Depth 6 -Compress) }
        if ($c.type -ne 'db2') { $lines += (@{ jsonrpc = '2.0'; id = $i++; method = 'tools/call'; params = @{ name = 'list_databases'; arguments = @{ connection = $Name } } } | ConvertTo-Json -Depth 6 -Compress) }
        $tmp = [IO.Path]::GetTempFileName()
        $encoding = [Console]::OutputEncoding
        try {
            [IO.File]::WriteAllLines($tmp, $lines)
            [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false   # the server writes UTF-8
            $launch = Join-Path $PSScriptRoot 'scripts\mcp\launch.ps1'
            $shell = if (Get-Command pwsh.exe -ErrorAction SilentlyContinue) { 'pwsh.exe' } else { 'powershell.exe' }
            $out = cmd /d /c "$shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$launch`" db < `"$tmp`" 2>nul"
            foreach ($line in $out) {
                $r = $line | ConvertFrom-Json
                if ($r.id -eq 0) { continue }
                Write-Host "[$(if ($r.result.isError) { 'FAIL' } else { 'ok' })] $($r.result.content[0].text)"
            }
        } finally { [Console]::OutputEncoding = $encoding; Remove-Item $tmp -ErrorAction SilentlyContinue }
    }
    'remove' {
        if (-not $Name) { throw '-Name is required' }
        $cfg = Read-Connections
        Set-JsonProperty $cfg 'connections' $Name $null
        Write-Json $ConnectionsFile $cfg
        Remove-RdSecret "db:$Name"
        if (@($cfg.connections.PSObject.Properties).Count -eq 0) { Unregister-Mcp $DbMcpName } else { Register-DbMcp }
        Write-Host "Connection $Name removed (configuration and Credential Manager)."
    }
    'register' { Register-DbMcp }   # rewrites the MCP entry (after moving the skill, for example)
}
