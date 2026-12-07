# Shared by install.ps1 and connection.ps1 (Windows PowerShell 5.1 and PowerShell 7).
# Load with: . "$PSScriptRoot\scripts\mcp\common.ps1"

$SkillName = 'runtime-diagnostics'
$ConfigDir = if ($env:RUNTIME_DIAGNOSTICS_CONFIG) { $env:RUNTIME_DIAGNOSTICS_CONFIG } else { Join-Path $env:USERPROFILE '.config\runtime-diagnostics' }
$ConnectionsFile = Join-Path $ConfigDir 'connections.json'   # no secrets: those live in the Credential Manager
$DbMcpName = if ($env:RUNTIME_DIAGNOSTICS_MCP_NAME) { $env:RUNTIME_DIAGNOSTICS_MCP_NAME } else { 'databases' }
. (Join-Path $PSScriptRoot 'secrets.ps1')

# GitHub Copilot (VS Code and Copilot CLI) reads user-level servers from $COPILOT_HOME/mcp-config.json
# (default ~/.copilot/mcp-config.json). The VS Code profile mcp.json belongs to the old "Local" mode: entries
# of this skill are removed from it so they do not show up twice.
function Get-CopilotFile { $h = if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $env:USERPROFILE '.copilot' }; Join-Path $h 'mcp-config.json' }
function Get-LegacyVsCodeFile { Join-Path $env:APPDATA 'Code\User\mcp.json' }
function Get-ClaudeSettingsFile { Join-Path $env:USERPROFILE '.claude\settings.json' }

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
function Remove-JsonEntry([string]$file, [string]$section, [string]$name) {
    if (-not (Test-Path $file)) { return }
    $cfg = Read-Json $file
    if ($cfg.PSObject.Properties[$section] -and $cfg.$section.PSObject.Properties[$name]) { Set-JsonProperty $cfg $section $name $null; Write-Json $file $cfg }
}

# Windows PowerShell 5.1 cannot add ordered dictionaries with "+"
function Join-Ordered($first, $second) {
    $r = [ordered]@{}
    foreach ($d in $first, $second) { foreach ($k in $d.Keys) { $r[$k] = $d[$k] } }
    $r
}

# Runs the Claude CLI discarding its output: in Windows PowerShell 5.1, stderr text from an .exe
# becomes an exception when $ErrorActionPreference is Stop
function Invoke-Claude([string[]]$arguments) {
    $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & claude @arguments 2>&1 | Out-Null; $LASTEXITCODE } finally { $ErrorActionPreference = $previous }
}

# MCP command that goes through launch.ps1, which reads the secrets from the Credential Manager.
function New-LaunchSpec([string]$kind, [string[]]$rest = @(), $env = $null) {
    $shell = if (Get-Command pwsh.exe -ErrorAction SilentlyContinue) { 'pwsh.exe' } else { 'powershell.exe' }
    $spec = @{ command = $shell; args = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'launch.ps1'), $kind) + $rest }
    if ($env) { $spec.env = $env }
    $spec
}

# Spec: hashtable @{ command = '...'; args = @(...); env = @{...} }. CLIENTS=claude,copilot restricts.
function Register-Mcp([string]$name, [hashtable]$spec) {
    $clients = if ($env:CLIENTS) { $env:CLIENTS -split ',' } else { 'claude', 'copilot' }
    $doneIn = @()
    $base = [ordered]@{ command = $spec.command; args = @($spec.args) }
    if ($spec.env) { $base.env = $spec.env }
    if ($clients -contains 'claude' -and (Get-Command claude -ErrorAction SilentlyContinue)) {
        $null = Invoke-Claude @('mcp', 'remove', '--scope', 'user', $name)
        $json = (Join-Ordered ([ordered]@{ type = 'stdio' }) $base) | ConvertTo-Json -Depth 10 -Compress
        # PowerShell 5.1 strips inner quotes when passing arguments to an .exe; 7.3+ does not
        if ($PSVersionTable.PSVersion.Major -lt 7) { $json = $json -replace '"', '\"' }
        if ((Invoke-Claude @('mcp', 'add-json', '--scope', 'user', $name, $json)) -eq 0) { $doneIn += 'Claude Code' }
    }
    if ($clients -contains 'copilot' -or $clients -contains 'vscode') {
        $file = Get-CopilotFile
        $cfg = Read-Json $file
        Set-JsonProperty $cfg 'mcpServers' $name ([pscustomobject](Join-Ordered ([ordered]@{ type = 'stdio'; tools = @('*') }) $base))
        Write-Json $file $cfg
        Remove-JsonEntry (Get-LegacyVsCodeFile) 'servers' $name
        $doneIn += "GitHub Copilot (VS Code and CLI, $file)"
    }
    if ($doneIn) { Write-Host "MCP $name registered in: $($doneIn -join ', ')" } else { Write-Warning "no client found to register $name" }
}

function Unregister-Mcp([string]$name) {
    if (Get-Command claude -ErrorAction SilentlyContinue) { $null = Invoke-Claude @('mcp', 'remove', '--scope', 'user', $name) }
    $file = Get-ClaudeSettingsFile
    if (Test-Path $file) {   # deny rules left by older versions of the skill
        $cfg = Read-Json $file
        if ($cfg.PSObject.Properties['permissions'] -and $cfg.permissions.PSObject.Properties['deny']) {
            $kept = @($cfg.permissions.deny | Where-Object { -not $_.StartsWith("mcp__${name}__") })
            if ($kept.Count -ne @($cfg.permissions.deny).Count) { Set-JsonProperty $cfg 'permissions' 'deny' $kept; Write-Json $file $cfg }
        }
    }
    Remove-JsonEntry (Get-CopilotFile) 'mcpServers' $name
    Remove-JsonEntry (Get-LegacyVsCodeFile) 'servers' $name
}

function Read-Connections {
    $cfg = Read-Json $ConnectionsFile
    if (-not $cfg.PSObject.Properties['connections']) { $cfg | Add-Member -NotePropertyName connections -NotePropertyValue ([pscustomobject]@{}) }
    $cfg
}
