<#
.SYNOPSIS
    Starts an MCP server of the runtime-diagnostics skill with its secrets taken from the Windows Credential
    Manager. The secrets go only into the environment of the child process: never into the MCP configuration,
    a file or the command line.

.DESCRIPTION
    launch.ps1 db                       read-only database server (DbMcp.java through jbang), every connection
                                        of connections.json; password of each in RD_PASSWORD_<NAME>
    launch.ps1 grafana <exe> [args...]  mcp-grafana with GRAFANA_SERVICE_ACCOUNT_TOKEN from the store
    Diagnostics go to stderr (the client's MCP log); stdout belongs to the protocol.
#>
param([Parameter(Mandatory, Position = 0)] [ValidateSet('db', 'grafana')] [string]$Kind,
      [Parameter(ValueFromRemainingArguments)] [string[]]$Rest)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'secrets.ps1')
$configDir = if ($env:RUNTIME_DIAGNOSTICS_CONFIG) { $env:RUNTIME_DIAGNOSTICS_CONFIG } else { Join-Path $env:USERPROFILE '.config\runtime-diagnostics' }

function Write-Log([string]$text) { [Console]::Error.WriteLine("runtime-diagnostics launch: $text") }

$psi = New-Object Diagnostics.ProcessStartInfo
$psi.UseShellExecute = $false   # inherits stdin/stdout/stderr: the client talks straight to the server

if ($Kind -eq 'db') {
    $file = Join-Path $configDir 'connections.json'
    if (-not (Test-Path $file)) { Write-Log "no $file; add a connection with connection.ps1 add" }
    $psi.EnvironmentVariables['RD_CONNECTIONS'] = $file
    if (Test-Path $file) {
        $connections = (Get-Content -Raw $file | ConvertFrom-Json).connections
        foreach ($name in $connections.PSObject.Properties.Name) {
            $secret = Get-RdSecret "db:$name"
            if ($null -eq $secret) { Write-Log "no password for $name in the Credential Manager (runtime-diagnostics:db:$name)"; continue }
            $psi.EnvironmentVariables['RD_PASSWORD_' + ($name.ToUpperInvariant() -replace '[^A-Z0-9]', '_')] = $secret
        }
    }
    $jbang = Get-Command jbang.cmd, jbang -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $jbang) { Write-Log 'jbang not found on PATH (install.ps1 -InstallJbang)'; exit 1 }
    $psi.FileName = $env:ComSpec
    $psi.Arguments = "/d /c `"`"$($jbang.Source)`" --quiet `"$(Join-Path $PSScriptRoot 'DbMcp.java')`"`""
} else {
    if (-not $Rest) { Write-Log 'usage: launch.ps1 grafana <mcp-grafana.exe> [args...]'; exit 1 }
    $token = Get-RdSecret 'grafana'
    if ($null -eq $token) { $token = $env:GRAFANA_SERVICE_ACCOUNT_TOKEN; if ($token) { Write-Log 'token taken from GRAFANA_SERVICE_ACCOUNT_TOKEN; move it to the Credential Manager with install.ps1 -SetGrafanaToken' } }
    if (-not $token) { Write-Log 'no Grafana token: run install.ps1 -SetGrafanaToken'; exit 1 }
    $psi.EnvironmentVariables['GRAFANA_SERVICE_ACCOUNT_TOKEN'] = $token
    $psi.FileName = $Rest[0]
    $psi.Arguments = (@($Rest | Select-Object -Skip 1) | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
}
Remove-Variable secret, token -ErrorAction SilentlyContinue

$process = [Diagnostics.Process]::Start($psi)
$process.WaitForExit()
exit $process.ExitCode
