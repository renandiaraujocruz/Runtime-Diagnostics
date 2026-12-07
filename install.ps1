<#
.SYNOPSIS
    Installs the runtime-diagnostics skill on Windows (equivalent of install.sh). Idempotent.

.DESCRIPTION
    - Links the skill into %USERPROFILE%\.agents\skills (GitHub Copilot and open standard) and
      %USERPROFILE%\.claude\skills (Claude Code) with junctions (no admin needed). Copilot also reads
      %USERPROFILE%\.copilot\skills, so the skill is never linked there (it would show up twice).
    - Checks jq, Git Bash (the analysis scripts are bash), node/npx (SQL Server MCP), jbang (DB2 MCP),
      PowerShell 7 (scripts\correlation.ps1) and Python 3 (scripts\thread_dump_summary.py).
    - Installs mcp-grafana at a pinned version, verifying the SHA-256 published with the release, and registers
      it as MCP "grafana" in Claude Code, VS Code (GitHub Copilot) and Copilot CLI.
    - Does not register databases: use .\connection.ps1 add ... for each one (as many as you need).
    Compatible with Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER GrafanaUrl
    Grafana URL (default: GRAFANA_URL). Without it the Grafana MCP is not registered.
    The token lives in the user variable GRAFANA_SERVICE_ACCOUNT_TOKEN, never in the MCP configuration.

.PARAMETER McpGrafanaVersion
    mcp-grafana version (default: MCP_GRAFANA_VERSION or 2.3.0).

.PARAMETER InstallJbang
    Installs jbang with the official installer (https://ps.jbang.dev) when missing.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.agents\skills\runtime-diagnostics\install.ps1" -GrafanaUrl https://grafana.example
#>
[CmdletBinding()]
param(
    [string]$GrafanaUrl = $env:GRAFANA_URL,
    [string]$McpGrafanaVersion = $(if ($env:MCP_GRAFANA_VERSION) { $env:MCP_GRAFANA_VERSION } else { '2.3.0' }),
    [switch]$InstallJbang,
    # Do not add the binaries folder to the user PATH (installs into temporary folders, tests)
    [switch]$KeepPath
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
. (Join-Path $PSScriptRoot 'scripts\mcp\common.ps1')
$skill = $PSScriptRoot
$binDir = if ($env:BIN_DIR) { $env:BIN_DIR } else { Join-Path $env:USERPROFILE '.local\bin' }
New-Item -ItemType Directory -Force $binDir, $ConnectionsDir | Out-Null

# 1. Dependencies
if (-not (Get-Command jq -ErrorAction SilentlyContinue)) { Write-Warning 'jq not found: the analysis scripts need it (winget install jqlang.jq).' }
if (-not (Get-Command npx -ErrorAction SilentlyContinue)) { Write-Warning 'node/npx not found: needed for SQL Server connections (dbhub). Install Node.js 20+.' }
if (-not (Get-Command jbang -ErrorAction SilentlyContinue)) {
    if ($InstallJbang) {
        Invoke-Expression "& { $(Invoke-RestMethod https://ps.jbang.dev) } app setup"
        $env:Path = "$env:USERPROFILE\.jbang\bin;$env:Path"
    } else { Write-Warning 'jbang not found: needed for DB2 connections. Run with -InstallJbang (it downloads Java 17+ when missing).' }
}
if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) { Write-Warning 'PowerShell 7 (pwsh) not found: needed for scripts\correlation.ps1 (winget install Microsoft.PowerShell).' }
$gitBash = @(
    $(if ($git = Get-Command git.exe -ErrorAction SilentlyContinue) { Join-Path (Split-Path (Split-Path $git.Source)) 'bin\bash.exe' }),
    "$env:ProgramFiles\Git\bin\bash.exe", "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $gitBash) { Write-Warning 'Git Bash not found: the skill .sh scripts run on it (https://git-scm.com/download/win).' }
$py = @('python3', 'python', 'py') | Where-Object {
    $c = Get-Command $_ -ErrorAction SilentlyContinue
    $c -and $c.Source -notlike '*\WindowsApps\*'   # skip the Microsoft Store alias stub
} | Select-Object -First 1
if (-not $py) { Write-Warning 'Python 3 not found: needed for scripts\thread_dump_summary.py (alternatives: scripts\thread-dump.sh in Git Bash, or "wsl python3").' }

# 2. mcp-grafana with SHA-256 verification
$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
$arch = switch ($arch) { 'AMD64' { 'x86_64' } 'ARM64' { 'arm64' } default { throw "unsupported architecture: $arch" } }
$exe = Join-Path $binDir 'mcp-grafana.exe'
$marker = Join-Path $binDir '.mcp-grafana-version'   # installed version (does not depend on running the binary)
$installed = if ((Test-Path $exe) -and (Test-Path $marker)) { (Get-Content $marker -TotalCount 1) } else { '' }
if ($installed -eq $McpGrafanaVersion) {
    Write-Host "mcp-grafana $McpGrafanaVersion already installed"
} else {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("mcp-grafana-" + [guid]::NewGuid())
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        $base = "https://github.com/grafana/mcp-grafana/releases/download/v$McpGrafanaVersion"
        $package = "mcp-grafana_Windows_$arch.zip"
        Invoke-WebRequest -UseBasicParsing "$base/$package" -OutFile "$tmp\$package"
        Invoke-WebRequest -UseBasicParsing "$base/mcp-grafana_${McpGrafanaVersion}_checksums.txt" -OutFile "$tmp\sums.txt"
        $line = Get-Content "$tmp\sums.txt" | Where-Object { $_ -match "^([0-9a-f]{64})\s+$([regex]::Escape($package))$" } | Select-Object -First 1
        if (-not $line -or (Get-FileHash -Algorithm SHA256 "$tmp\$package").Hash -ne ($line -split '\s+')[0].ToUpperInvariant()) { throw "checksum of $package does not match" }
        Expand-Archive "$tmp\$package" -DestinationPath "$tmp\x" -Force
        try {
            Copy-Item (Get-ChildItem "$tmp\x" -Recurse -Filter 'mcp-grafana.exe' | Select-Object -First 1).FullName $exe -Force -ErrorAction Stop
            Set-Content -Path $marker -Value $McpGrafanaVersion -Encoding ASCII
            Write-Host "mcp-grafana $McpGrafanaVersion installed at $exe"
        } catch [System.IO.IOException] {
            # Windows locks a running executable: an AI client has the Grafana MCP open
            Write-Warning "mcp-grafana.exe is in use by a running client; kept the current binary. Close Claude Code / VS Code / Copilot CLI and run the installer again to install $McpGrafanaVersion."
        }
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}
$parts = @([Environment]::GetEnvironmentVariable('Path', 'User') -split ';' | Where-Object { $_ })
if (-not $KeepPath -and $parts -notcontains $binDir) {
    [Environment]::SetEnvironmentVariable('Path', (($parts + $binDir) -join ';'), 'User')
    Write-Host "$binDir added to the user PATH (reopen terminals, VS Code and Claude Code)"
}

if ($GrafanaUrl) {
    Register-Mcp 'grafana' @{ command = $exe; args = @('--transport', 'stdio'); env = [ordered]@{ GRAFANA_URL = $GrafanaUrl } }
    if (-not ($env:GRAFANA_SERVICE_ACCOUNT_TOKEN -or [Environment]::GetEnvironmentVariable('GRAFANA_SERVICE_ACCOUNT_TOKEN', 'User'))) {
        Write-Warning 'Set the user variable GRAFANA_SERVICE_ACCOUNT_TOKEN (Settings > Environment variables); the Grafana MCP reads the token from it.'
    }
} else { Write-Warning 'GrafanaUrl not given: Grafana MCP not registered.' }

# 3. Skill in ~\.agents\skills (GitHub Copilot and open standard) and ~\.claude\skills (Claude Code).
#    Copilot reads ~\.copilot\skills and ~\.agents\skills: a link in ~\.copilot\skills would duplicate the skill.
$skillReal = [IO.Path]::GetFullPath($skill).TrimEnd('\')
foreach ($client in '.agents', '.claude') {
    $dir = Join-Path $env:USERPROFILE "$client\skills"
    $link = Join-Path $dir $SkillName
    if ([IO.Path]::GetFullPath($link).TrimEnd('\') -eq $skillReal) { continue }   # the skill already lives here
    if (Test-Path $link) {
        $item = Get-Item $link -Force
        $target = if ($item.LinkType) { @($item.Target)[0] } else { $item.FullName }
        if ([IO.Path]::GetFullPath($target).TrimEnd('\') -ne $skillReal) { Write-Warning "$link already exists and points to $target; left as is." }
        continue
    }
    New-Item -ItemType Directory -Force $dir | Out-Null
    New-Item -ItemType Junction -Path $link -Target $skill | Out-Null
    Write-Host "Skill linked at $link"
}
$stale = Join-Path $env:USERPROFILE ".copilot\skills\$SkillName"
if (Test-Path $stale) {
    $item = Get-Item $stale -Force
    if ($item.LinkType -and [IO.Path]::GetFullPath(@($item.Target)[0]).TrimEnd('\') -eq $skillReal) {
        $item.Delete()   # removes the junction only, never the contents
        Write-Host "Removed $stale (it duplicated the skill in Copilot)"
    }
}

# 4. Bash scripts with CRLF do not run in Git Bash
$withCrlf = Get-ChildItem (Join-Path $skill '*.sh'), (Join-Path $skill 'scripts\*.sh'), (Join-Path $skill 'scripts\*.py'), (Join-Path $skill 'scripts\mcp\*.sh') |
    Where-Object { [IO.File]::ReadAllText($_.FullName).Contains("`r`n") }
if ($withCrlf) { Write-Warning "scripts with CRLF ($($withCrlf.Name -join ', ')); run 'git -C `"$skill`" add --renormalize .' or clone again" }

Write-Host ''
Write-Host 'Done. Next steps:'
Write-Host "  1. Register databases:  $skill\connection.ps1 add -Type db2 -Name app-prod -Server ... -Port ... -Database ... -User ..."
Write-Host '  2. Restart Claude Code / VS Code to load the MCPs.'
Write-Host '  3. Ask for the diagnosis as usual (e.g. "application X has been slow since yesterday").'
