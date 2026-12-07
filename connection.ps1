<#
.SYNOPSIS
    Adds, lists, tests and removes database connections of the runtime-diagnostics skill on Windows
    (equivalent of connection.sh), and configures and opens their tunnels.

.DESCRIPTION
    One connection = one server (or DB2 instance) and one login. Every connection is served by a single MCP
    server, "databases" (name from RUNTIME_DIAGNOSTICS_MCP_NAME), registered in Claude Code and GitHub Copilot
    (VS Code and Copilot CLI, ~/.copilot/mcp-config.json). Its tools take the connection and, optionally, the
    database: SQL Server and PostgreSQL reach every database the login can open; DB2 opens one connection per
    database, so list the instance's databases in -Databases.
    The password is read without echo (or from CONNECTION_PASSWORD) and stored only in the Windows Credential
    Manager (runtime-diagnostics:db:<name>). connections.json keeps host, port, login and databases, never the
    password.
    Tunnels: a database this machine does not reach directly gets -Tunnel ssh (through a bastion host) or
    -Tunnel kubectl|oc (port-forward to a service or pod). The MCP opens the tunnel by itself when that needs no
    prompt (SSH key or agent, kubectl/oc already logged in); otherwise it answers with the command to run, and
    "connection.ps1 tunnel -Name <name>" runs it in this terminal so you can type the credentials.
    Read-only: the server only runs single SELECT/WITH/VALUES statements, on a read-only connection, and rolls
    back every call; the real boundary is a login without write permission (scripts\sql\<db>\01-*.sql).

.EXAMPLE
    .\connection.ps1 add -Type sqlserver -Name sales -Server sql.example -Port 1433 -User monitor
.EXAMPLE
    .\connection.ps1 add -Type db2 -Name core -Server db2.internal -Port 50000 -User MONITOR -Databases DB1,DB2 -Tunnel ssh -Via me@bastion.example
.EXAMPLE
    .\connection.ps1 set-tunnel -Name core -Tunnel oc -Namespace databases -Target svc/db2 -RemotePort 50000
.EXAMPLE
    .\connection.ps1 tunnel -Name core
.EXAMPLE
    .\connection.ps1 list
.EXAMPLE
    .\connection.ps1 test -Name core
.EXAMPLE
    .\connection.ps1 remove -Name core
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)] [ValidateSet('add', 'list', 'test', 'remove', 'register', 'set-tunnel', 'tunnel')] [string]$Action,
    [ValidateSet('sqlserver', 'db2', 'postgresql')] [string]$Type,
    [ValidatePattern('^[a-z0-9][a-z0-9-]*$')] [string]$Name,
    [string]$Server,               # the database address as its network sees it (behind a tunnel: as the bastion sees it)
    [int]$Port,
    [string[]]$Databases = @(),    # the first is the default; DB2: every database of the instance to reach
    [string]$User,
    [ValidateSet('disable', 'require', 'verify')] [string]$Ssl = 'disable',
    # tunnel
    [ValidateSet('ssh', 'kubectl', 'oc', 'none')] [string]$Tunnel,
    [string]$Via,                  # ssh: user@bastion
    [int]$ViaPort = 22,
    [string]$Jump,                 # ssh: extra jump host (-J)
    [string]$RemoteHost,           # set-tunnel: database host as the bastion sees it
    [int]$RemotePort,              # set-tunnel: database port behind the tunnel
    [int]$LocalPort,               # local end (default: the database port)
    [string]$Namespace, [string]$Context, [string]$Target,   # kubectl/oc: -n, --context, svc/<name> or pod/<name>
    [switch]$NoAutoTunnel          # never open it automatically; the MCP only gives the command
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\mcp\common.ps1')

function Register-DbMcp { Register-Mcp $DbMcpName (New-LaunchSpec 'db') }

# Applies the tunnel parameters to a connection entry (ordered dictionary or object): the database address
# moves into the tunnel and the connection points to the local end.
function Set-TunnelOn($entry, [string]$remoteHost, [int]$remotePort) {
    if ($Tunnel -eq 'ssh' -and -not $Via) { throw '-Via user@bastion is required for -Tunnel ssh' }
    if ($Tunnel -in 'kubectl', 'oc' -and -not $Target) { throw "-Target (svc/<name> or pod/<name>) is required for -Tunnel $Tunnel" }
    if ($Tunnel -eq 'ssh' -and -not $remoteHost) { throw '-RemoteHost (the database host as the bastion sees it) is required' }
    $t = [ordered]@{ type = $Tunnel; remote_port = $remotePort }
    if ($remoteHost) { $t.remote_host = $remoteHost }   # kubectl/oc do not use it, but "-Tunnel none" restores it
    if ($Tunnel -eq 'ssh') { $t.via = $Via; if ($ViaPort -ne 22) { $t.via_port = $ViaPort }; if ($Jump) { $t.jump = $Jump } }
    else { $t.target = $Target; if ($Namespace) { $t.namespace = $Namespace }; if ($Context) { $t.context = $Context } }
    if ($NoAutoTunnel) { $t.auto = $false }
    $entry.host = '127.0.0.1'
    $entry.port = if ($LocalPort) { $LocalPort } else { $remotePort }
    $entry.tunnel = [pscustomobject]$t
}

function Get-TunnelCommand($c) {
    $t = $c.tunnel
    if ($t.type -eq 'ssh') {
        $a = @('-N', '-L', "127.0.0.1:$($c.port):$($t.remote_host):$($t.remote_port)", '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=30')
        if ($t.PSObject.Properties['via_port']) { $a += '-p', "$($t.via_port)" }
        if ($t.PSObject.Properties['jump']) { $a += '-J', $t.jump }
        return @('ssh') + $a + @($t.via)
    }
    $a = @($t.type)
    if ($t.PSObject.Properties['context']) { $a += '--context', $t.context }
    if ($t.PSObject.Properties['namespace']) { $a += '-n', $t.namespace }
    $a + @('port-forward', '--address', '127.0.0.1', $t.target, "$($c.port):$($t.remote_port)")
}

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
        if ($Tunnel -and $Tunnel -ne 'none') { Set-TunnelOn $entry $(if ($RemoteHost) { $RemoteHost } else { $Server }) $(if ($RemotePort) { $RemotePort } else { $Port }) }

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
    'set-tunnel' {
        if (-not $Name -or -not $Tunnel) { throw '-Name and -Tunnel are required' }
        $cfg = Read-Connections
        $c = $cfg.connections.$Name
        if (-not $c) { throw "unknown connection: $Name" }
        $hasTunnel = [bool]$c.PSObject.Properties['tunnel']
        $isLocal = $c.host -in 'localhost', '127.0.0.1', '::1'
        if ($Tunnel -eq 'none') {
            if (-not $hasTunnel) { Write-Host "$Name has no tunnel"; return }
            $c.host = if ($RemoteHost) { $RemoteHost } elseif ($c.tunnel.PSObject.Properties['remote_host']) { $c.tunnel.remote_host } else { throw '-RemoteHost is required' }
            $c.port = $c.tunnel.remote_port
            $c.PSObject.Properties.Remove('tunnel')
        } else {
            $remoteH = if ($RemoteHost) { $RemoteHost } elseif ($hasTunnel -and $c.tunnel.PSObject.Properties['remote_host']) { $c.tunnel.remote_host } elseif (-not $isLocal) { $c.host } else { '' }
            $remoteP = if ($RemotePort) { $RemotePort } elseif ($hasTunnel) { [int]$c.tunnel.remote_port } else { [int]$c.port }
            if (-not $LocalPort -and ($hasTunnel -or $isLocal)) { $LocalPort = [int]$c.port }   # keep the local port in use
            $entry = [ordered]@{}; foreach ($p in $c.PSObject.Properties) { $entry[$p.Name] = $p.Value }
            Set-TunnelOn $entry $remoteH $remoteP
            $c = [pscustomobject]$entry
        }
        Set-JsonProperty $cfg 'connections' $Name $c
        Write-Json $ConnectionsFile $cfg
        if ($Tunnel -ne 'none') { Write-Host "Tunnel of ${Name}: $((Get-TunnelCommand $c) -join ' ')" } else { Write-Host "Tunnel of $Name removed" }
        Write-Host 'Restart the AI client to load the change.'
    }
    'tunnel' {
        if (-not $Name) { throw '-Name is required' }
        $c = (Read-Connections).connections.$Name
        if (-not $c) { throw "unknown connection: $Name" }
        if (-not $c.PSObject.Properties['tunnel']) { throw "$Name has no tunnel: configure it with set-tunnel" }
        $cmd = @(Get-TunnelCommand $c)
        Write-Host "Opening the tunnel of $Name (keep this terminal open; Ctrl+C closes it):"
        Write-Host "  $($cmd -join ' ')"
        & $cmd[0] @($cmd | Select-Object -Skip 1)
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
                Tunnel = $(if ($c.PSObject.Properties['tunnel']) { "$($c.tunnel.type) $(if ($c.tunnel.type -eq 'ssh') { "$($c.tunnel.via) -> $($c.tunnel.remote_host):$($c.tunnel.remote_port)" } else { "$($c.tunnel.target):$($c.tunnel.remote_port)" })" } else { '-' })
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
