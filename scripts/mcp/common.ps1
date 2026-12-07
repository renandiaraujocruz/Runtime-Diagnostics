# Shared by install.ps1 and connection.ps1 (Windows PowerShell 5.1 and PowerShell 7).
# Load with: . "$PSScriptRoot\scripts\mcp\common.ps1"

$SkillName = 'runtime-diagnostics'
$ConfigDir = if ($env:RUNTIME_DIAGNOSTICS_CONFIG) { $env:RUNTIME_DIAGNOSTICS_CONFIG } else { Join-Path $env:USERPROFILE '.config\runtime-diagnostics' }
$ConnectionsDir = Join-Path $ConfigDir 'connections'
$McpPrefix = if ($env:RUNTIME_DIAGNOSTICS_MCP_PREFIX) { $env:RUNTIME_DIAGNOSTICS_MCP_PREFIX } else { 'db-' }

function Get-VsCodeFile { Join-Path $env:APPDATA 'Code\User\mcp.json' }
function Get-CopilotCliFile { Join-Path $env:USERPROFILE '.copilot\mcp-config.json' }

function Read-Json([string]$file) {
    if ((Test-Path $file) -and (Get-Item $file).Length -gt 0) { Get-Content -Raw $file | ConvertFrom-Json } else { [pscustomobject]@{} }
}
function Write-Json([string]$file, $object) {
    New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
    $tmp = "$file.tmp"
    [IO.File]::WriteAllText($tmp, ($object | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))
    # .NET API: Move-Item treats short paths (USER~1) and brackets as wildcards
    if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
    [IO.File]::Move($tmp, $file)
}
function Set-JsonProperty($object, [string]$section, [string]$name, $value) {
    if (-not $object.PSObject.Properties[$section]) { $object | Add-Member -NotePropertyName $section -NotePropertyValue ([pscustomobject]@{}) }
    $target = $object.$section
    if ($target.PSObject.Properties[$name]) { $target.PSObject.Properties.Remove($name) }
    if ($null -ne $value) { $target | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}

# Windows PowerShell 5.1 cannot add ordered dictionaries with "+"
function Join-Ordered($first, $second) {
    $r = [ordered]@{}
    foreach ($d in $first, $second) { foreach ($k in $d.Keys) { $r[$k] = $d[$k] } }
    $r
}

function Get-ClaudeSettingsFile { Join-Path $env:USERPROFILE '.claude\settings.json' }

# Runs the Claude CLI discarding its output: in Windows PowerShell 5.1, stderr text from an .exe
# becomes an exception when $ErrorActionPreference is Stop
function Invoke-Claude([string[]]$arguments) {
    $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & claude @arguments 2>&1 | Out-Null; $LASTEXITCODE } finally { $ErrorActionPreference = $previous }
}

# Spec: hashtable @{ command = '...'; args = @(...); env = @{...} }
# Allowed: tools enabled in Copilot CLI (default: all).
# Blocked: tools denied in Claude Code (permissions.deny), e.g. write_query, create_table.
function Register-Mcp([string]$name, [hashtable]$spec, [string[]]$Allowed = @('*'), [string[]]$Blocked = @()) {
    $clients = if ($env:CLIENTS) { $env:CLIENTS -split ',' } else { 'claude', 'vscode', 'copilot' }
    $doneIn = @()
    $base = [ordered]@{ command = $spec.command; args = @($spec.args) }
    if ($spec.env) { $base.env = $spec.env }
    if ($clients -contains 'claude' -and (Get-Command claude -ErrorAction SilentlyContinue)) {
        $null = Invoke-Claude @('mcp', 'remove', '--scope', 'user', $name)
        $json = (Join-Ordered ([ordered]@{ type = 'stdio' }) $base) | ConvertTo-Json -Depth 10 -Compress
        # PowerShell 5.1 strips inner quotes when passing arguments to an .exe; 7.3+ does not
        if ($PSVersionTable.PSVersion.Major -lt 7) { $json = $json -replace '"', '\"' }
        if ((Invoke-Claude @('mcp', 'add-json', '--scope', 'user', $name, $json)) -eq 0) {
            $doneIn += 'Claude Code'
            if ($Blocked) {
                $file = Get-ClaudeSettingsFile; $cfg = Read-Json $file
                if (-not $cfg.PSObject.Properties['permissions']) { $cfg | Add-Member -NotePropertyName permissions -NotePropertyValue ([pscustomobject]@{}) }
                $current = @(if ($cfg.permissions.PSObject.Properties['deny']) { $cfg.permissions.deny })
                $new = @($current + ($Blocked | ForEach-Object { "mcp__${name}__$_" }) | Select-Object -Unique)
                Set-JsonProperty $cfg 'permissions' 'deny' $new; Write-Json $file $cfg
            }
        }
    }
    $vscode = Get-VsCodeFile
    if ($clients -contains 'vscode' -and (Test-Path (Split-Path $vscode))) {
        $cfg = Read-Json $vscode; Set-JsonProperty $cfg 'servers' $name ([pscustomobject](Join-Ordered ([ordered]@{ type = 'stdio' }) $base)); Write-Json $vscode $cfg
        $doneIn += 'VS Code/Copilot'
        if ($Blocked) { Write-Warning "in VS Code, untick $($Blocked -join ', ') of server $name under 'Configure tools' in the chat (mcp.json does not filter tools)." }
    }
    $cli = Get-CopilotCliFile
    if ($clients -contains 'copilot' -and (Test-Path (Split-Path $cli))) {
        $cfg = Read-Json $cli; Set-JsonProperty $cfg 'mcpServers' $name ([pscustomobject](Join-Ordered ([ordered]@{ type = 'local'; tools = @($Allowed) }) $base)); Write-Json $cli $cfg
        $doneIn += 'Copilot CLI'
    }
    if ($doneIn) { Write-Host "MCP $name registered in: $($doneIn -join ', ')" } else { Write-Warning "no client (Claude Code, VS Code, Copilot CLI) found to register $name" }
}

function Unregister-Mcp([string]$name) {
    if (Get-Command claude -ErrorAction SilentlyContinue) { $null = Invoke-Claude @('mcp', 'remove', '--scope', 'user', $name) }
    $file = Get-ClaudeSettingsFile
    if (Test-Path $file) {
        $cfg = Read-Json $file
        if ($cfg.PSObject.Properties['permissions'] -and $cfg.permissions.PSObject.Properties['deny']) {
            Set-JsonProperty $cfg 'permissions' 'deny' @($cfg.permissions.deny | Where-Object { -not $_.StartsWith("mcp__${name}__") })
            Write-Json $file $cfg
        }
    }
    foreach ($pair in @(@((Get-VsCodeFile), 'servers'), @((Get-CopilotCliFile), 'mcpServers'))) {
        if (Test-Path $pair[0]) { $cfg = Read-Json $pair[0]; Set-JsonProperty $cfg $pair[1] $name $null; Write-Json $pair[0] $cfg }
    }
}

# On Windows MCP clients do not go through a shell: .cmd (npx, jbang) runs via cmd /c
function New-CommandSpec([string]$program, [string[]]$arguments) { @{ command = 'cmd'; args = @('/c', $program) + $arguments } }

# Makes the file accessible to the current user only. icacls instead of Set-Acl: Set-Acl also rewrites
# the audit list (SACL) and needs SeSecurityPrivilege, which regular users lack.
function Protect-File([string]$file) {
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls $file /inheritance:r /grant:r "${me}:(R,W)" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "could not restrict the permissions of $file" }
}
