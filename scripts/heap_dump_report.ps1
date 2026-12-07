<#
.SYNOPSIS
    PowerShell equivalent of heap_dump_report.sh (Windows PowerShell 5.1 / PowerShell 7).

.DESCRIPTION
    heap_dump_report.ps1 <heap.hprof>                  Eclipse MAT headless (ParseHeapDump.bat): Leak Suspects,
                                                       System Overview, Top Components -> text under <heap>_mat\
    heap_dump_report.ps1 <histo1.txt> [histo2.txt ...] Class histograms (jcmd GC.class_histogram / jmap -histo):
                                                       top classes of the last one and growth first -> last.
    Env: MAT_HOME (folder with ParseHeapDump.bat), TOP (default 25).
#>
param([Parameter(Mandatory, ValueFromRemainingArguments)][string[]]$Files)
$ErrorActionPreference = 'Stop'
$top = if ($env:TOP) { [int]$env:TOP } else { 25 }

function Find-Mat {
    $candidates = @()
    if ($env:MAT_HOME) { $candidates += (Join-Path $env:MAT_HOME 'ParseHeapDump.bat') }
    $cmd = Get-Command ParseHeapDump.bat -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $candidates += "$env:USERPROFILE\mat\ParseHeapDump.bat", "$env:ProgramFiles\mat\ParseHeapDump.bat", 'C:\mat\ParseHeapDump.bat'
    $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}

function ConvertFrom-Html([string]$html) {
    $t = $html -replace '(?i)<br[^>]*>', "`n" -replace '(?i)</(tr|p|div|h[1-6]|li)>', "`n" -replace '(?i)</t[dh]>', ' | ' -replace '<[^>]*>', ''
    $t = $t -replace '&nbsp;', ' ' -replace '&lt;', '<' -replace '&gt;', '>' -replace '&quot;', '"' -replace '&raquo;', '»' -replace '&#\d+;', '' -replace '&amp;', '&' -replace 'Skip to main content', ''
    ($t -split "`n" | ForEach-Object { ($_ -replace '[ \t]+', ' ').Trim() } | Where-Object { $_ -notmatch '^[ |]*$' }) -join "`n"
}

function Read-Histogram([string]$path) {
    $map = @{}
    foreach ($line in [IO.File]::ReadLines((Resolve-Path $path))) {
        if ($line -match '^\s*\d+:\s+(\d+)\s+(\d+)\s+(\S+)') { $map[$Matches[3]] = @([long]$Matches[1], [long]$Matches[2]) }
    }
    $map
}

$first = $Files[0]
if ($first -match '\.(hprof|hprof\.gz|bin)$') {
    if (-not (Test-Path $first)) { throw "ERROR: $first not found" }
    $mat = Find-Mat
    if (-not $mat) {
        [Console]::Error.WriteLine(@'
Eclipse MAT not found (set MAT_HOME to the folder containing ParseHeapDump.bat).
- Download: https://eclipse.dev/mat/download/ (standalone; MAT 1.17+ requires Java 21+).
- Set the memory in MemoryAnalyzer.ini (-Xmx larger than the analyzed heap, e.g. -Xmx8g).
- Alternative without MAT: while the application is running, collect 2-3 histograms spaced in time
    jcmd <pid> GC.class_histogram > histo-HHMMSS.txt
  and run this script on them to see growth per class.
'@)
        exit 3
    }
    $heap = (Resolve-Path $first).Path
    $base = $heap -replace '\.[^.\\]+$', ''
    $out = "${base}_mat"
    [Console]::Error.WriteLine("Running MAT headless ($mat) — this may take several minutes and needs memory ~ heap size...")
    & $mat $heap 'org.eclipse.mat.api:suspects' 'org.eclipse.mat.api:overview' 'org.eclipse.mat.api:top_components' 2>&1 | ForEach-Object { [Console]::Error.WriteLine($_) }
    New-Item -ItemType Directory -Force $out | Out-Null
    $zips = @('Leak_Suspects', 'System_Overview', 'Top_Components') | ForEach-Object { "${base}_$_.zip" } | Where-Object { Test-Path $_ }
    if (-not $zips) { throw 'ERROR: MAT did not produce the .zip reports next to the heap' }
    foreach ($z in $zips) {
        $name = ([IO.Path]::GetFileNameWithoutExtension($z)) -replace ('^' + [regex]::Escape([IO.Path]::GetFileName($base)) + '_'), ''
        $dir = Join-Path $out $name
        Expand-Archive -Path $z -DestinationPath $dir -Force
        $pages = @(Join-Path $dir 'index.html') + @(Get-ChildItem (Join-Path $dir 'pages') -Filter *.html -ErrorAction SilentlyContinue | ForEach-Object FullName)
        ($pages | Where-Object { Test-Path $_ } | ForEach-Object { ConvertFrom-Html ([IO.File]::ReadAllText($_)) }) -join "`n" |
            Set-Content -Encoding utf8 (Join-Path $out "$name.txt")
    }
    "# MAT reports (text) in $out"
    Get-ChildItem $out -Filter *.txt | ForEach-Object { "- $($_.FullName) ($((Get-Content $_.FullName).Count) lines)" }
    ''
    '## Leak Suspects (beginning)'
    $ls = Join-Path $out 'Leak_Suspects.txt'
    if (Test-Path $ls) { Get-Content $ls -TotalCount 80 } else { '(no Leak Suspects)' }
    exit 0
}

$histos = @()
foreach ($f in $Files) {
    if (-not (Test-Path $f)) { throw "ERROR: $f not found" }
    $h = Read-Histogram $f
    if (-not $h.Count) { [Console]::Error.WriteLine("ERROR: $f does not look like a histogram (jcmd GC.class_histogram / jmap -histo)"); exit 1 }
    $histos += , $h
}
$last = $histos[-1]
'# Class histogram'
''
"## Top $top by bytes — $($Files[-1])"
'| Class | Instances | Bytes |'
'|---|---:|---:|'
$last.GetEnumerator() | Sort-Object { $_.Value[1] } -Descending | Select-Object -First $top |
    ForEach-Object { '| `{0}` | {1} | {2} |' -f $_.Key, $_.Value[0], $_.Value[1] }

if ($histos.Count -ge 2) {
    $h0 = $histos[0]
    ''
    "## Growth: $($Files[0]) → $($Files[-1]) (top $top by Δ bytes)"
    '| Class | Δ instances | Δ bytes | Bytes at end |'
    '|---|---:|---:|---:|'
    $last.GetEnumerator() | ForEach-Object {
        $prev = if ($h0.ContainsKey($_.Key)) { $h0[$_.Key] } else { @(0, 0) }
        [pscustomobject]@{ Class = $_.Key; DI = $_.Value[0] - $prev[0]; DB = $_.Value[1] - $prev[1]; End = $_.Value[1] }
    } | Where-Object { $_.DB -gt 0 } | Sort-Object DB -Descending | Select-Object -First $top |
        ForEach-Object { '| `{0}` | {1:+#;-#;+0} | {2:+#;-#;+0} | {3} |' -f $_.Class, $_.DI, $_.DB, $_.End }
    if ($histos.Count -ge 3) {
        ''
        'Classes that grew (bytes) in **every** consecutive interval:'
        $mono = @($h0.Keys | Where-Object {
                $k = $_; $ok = $true
                for ($i = 1; $i -lt $histos.Count; $i++) {
                    if (-not $histos[$i].ContainsKey($k) -or -not $histos[$i - 1].ContainsKey($k) -or $histos[$i][$k][1] -le $histos[$i - 1][$k][1]) { $ok = $false; break }
                }
                $ok
            } | Sort-Object { $_ } -Culture 'en-US')
        "- $($mono.Count) classes; first: $(($mono | Select-Object -First 15 | ForEach-Object { '`' + $_ + '`' }) -join ',')"
    }
}
