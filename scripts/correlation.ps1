<#
.SYNOPSIS
    Correlation, lag, Granger causality and partial correlation between time series.

.DESCRIPTION
    Reads a CSV in the common time,series,value format (prometheus-csv.sh, hourly-series.sql for
    SQL Server or DB2, or rows-to-csv.sh) and, for each requested pair, computes:
      - Pearson and Spearman at the same instant;
      - Spearman with a lag from -MaxLag to +MaxLag steps (lag > 0: the second series comes first);
      - Granger in both directions (on ranks, lags 1..GrangerLags);
      - partial Spearman controlling for each series in -Controls.
    Interpretation in lenses/causality.md. Runs on PowerShell 7 (Windows, Linux and macOS).
    The legacy header tempo,serie,valor is also accepted.

.PARAMETER Path
    CSV with header time,series,value (any case).

.PARAMETER Pairs
    Pairs "seriesA~seriesB". Use * to match the label suffix: "ws_s|*~mdb_s|*" pairs series with the
    same suffix (e.g. the same server). Without -Pairs, lists the available series.

.PARAMETER Controls
    Series prefixes for the partial correlation (the label suffix is the same as the pair's), e.g. connections_s,cpu.

.EXAMPLE
    pwsh scripts/correlation.ps1 -Path series.csv -Pairs 'ws_s|*~db_s|*' -Controls connections_s,cpu
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$Path,
    [string[]]$Pairs,
    [string[]]$Controls = @(),
    [int]$MaxLag = 5,
    [int]$GrangerLags = 3
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$inv = [Globalization.CultureInfo]::InvariantCulture

# --- reading: series -> (time -> value); time kept as sortable text
$series = @{}
foreach ($l in Import-Csv $Path) {
    $p = @{}; foreach ($k in $l.PSObject.Properties) { $p[$k.Name.ToLowerInvariant()] = $k.Value }
    $time = if ($p.ContainsKey('time')) { $p['time'] } else { $p['tempo'] }
    $name = if ($p.ContainsKey('series')) { $p['series'] } else { $p['serie'] }
    $raw = if ($p.ContainsKey('value')) { $p['value'] } else { $p['valor'] }
    $v = 0.0
    if (-not [double]::TryParse($raw, [Globalization.NumberStyles]::Float, $inv, [ref]$v)) { continue }
    if ([double]::IsNaN($v) -or [double]::IsInfinity($v)) { continue }
    if (-not $series.ContainsKey($name)) { $series[$name] = [Collections.Generic.SortedDictionary[string,double]]::new() }
    $series[$name][[string]$time] = $v
}
if (-not $Pairs) {
    "Available series ($($series.Count)):"; $series.Keys | Sort-Object | ForEach-Object { "  $_ ($($series[$_].Count) points)" }; return
}

# --- statistics
function Pearson([double[]]$a, [double[]]$b) {
    $n = $a.Length; if ($n -lt 30) { return [double]::NaN }
    $ma = ($a | Measure-Object -Average).Average; $mb = ($b | Measure-Object -Average).Average
    $sab = 0.0; $saa = 0.0; $sbb = 0.0
    for ($i = 0; $i -lt $n; $i++) { $da = $a[$i] - $ma; $db = $b[$i] - $mb; $sab += $da * $db; $saa += $da * $da; $sbb += $db * $db }
    if ($saa -eq 0 -or $sbb -eq 0) { return [double]::NaN }
    $sab / [math]::Sqrt($saa * $sbb)
}
function Ranks([double[]]$v) {
    if ($v.Length -eq 0) { return , [double[]]@() }
    $idx = [int[]](0..($v.Length - 1)); [Array]::Sort([double[]]$v.Clone(), $idx)
    $r = [double[]]::new($v.Length); $i = 0
    while ($i -lt $idx.Length) {
        $k = $i; while ($k + 1 -lt $idx.Length -and $v[$idx[$k + 1]] -eq $v[$idx[$i]]) { $k++ }
        for ($m = $i; $m -le $k; $m++) { $r[$idx[$m]] = ($i + $k) / 2.0 + 1 }
        $i = $k + 1
    }
    , $r
}
# Aligns A(t) with B(t - lag) by position on the common time axis
function Align($sa, $sb, [int]$lag) {
    $set = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach ($t in $sa.Keys) { [void]$set.Add($t) }
    foreach ($t in $sb.Keys) { [void]$set.Add($t) }
    $all = [string[]]::new($set.Count); $set.CopyTo($all)
    $pos = @{}; for ($i = 0; $i -lt $all.Length; $i++) { $pos[$all[$i]] = $i }
    $a = [Collections.Generic.List[double]]::new(); $b = [Collections.Generic.List[double]]::new()
    foreach ($t in $sa.Keys) {
        $j = $pos[$t] - $lag
        if ($j -lt 0 -or $j -ge $all.Length) { continue }
        $tb = $all[$j]
        if ($sb.ContainsKey($tb)) { $a.Add($sa[$t]); $b.Add($sb[$tb]) }
    }
    , @($a.ToArray(), $b.ToArray())
}
function Spearman($sa, $sb, [int]$lag = 0) { $p = Align $sa $sb $lag; if ($p[0].Length -lt 30) { return [double]::NaN }; Pearson (Ranks $p[0]) (Ranks $p[1]) }
function RSS([double[]]$y, $X) {
    $n = $y.Length; $k = $X.Count + 1
    $A = New-Object 'double[,]' $k, ($k + 1)
    for ($i = 0; $i -lt $n; $i++) {
        $row = [double[]]::new($k); $row[0] = 1.0; for ($p = 1; $p -lt $k; $p++) { $row[$p] = $X[$p - 1][$i] }
        for ($p = 0; $p -lt $k; $p++) { for ($q = 0; $q -lt $k; $q++) { $A[$p, $q] += $row[$p] * $row[$q] }; $A[$p, $k] += $row[$p] * $y[$i] }
    }
    for ($c = 0; $c -lt $k; $c++) {
        $piv = $c; for ($r = $c + 1; $r -lt $k; $r++) { $vr = $A[$r, $c]; $vp = $A[$piv, $c]; if ([math]::Abs($vr) -gt [math]::Abs($vp)) { $piv = $r } }
        for ($q = 0; $q -le $k; $q++) { $t = $A[$c, $q]; $A[$c, $q] = $A[$piv, $q]; $A[$piv, $q] = $t }
        for ($r = 0; $r -lt $k; $r++) { if ($r -ne $c -and $A[$c, $c] -ne 0) { $f = $A[$r, $c] / $A[$c, $c]; for ($q = $c; $q -le $k; $q++) { $A[$r, $q] -= $f * $A[$c, $q] } } }
    }
    $beta = for ($c = 0; $c -lt $k; $c++) { if ($A[$c, $c] -ne 0) { $A[$c, $k] / $A[$c, $c] } else { 0.0 } }
    $sum = 0.0
    for ($i = 0; $i -lt $n; $i++) { $pred = $beta[0]; for ($p = 1; $p -lt $k; $p++) { $pred += $beta[$p] * $X[$p - 1][$i] }; $e = $y[$i] - $pred; $sum += $e * $e }
    $sum
}
# Granger on ranks: does the past of "cause" improve the prediction of "effect"?
function Granger($effect, $cause, [int]$L) {
    $p = Align $effect $cause 0
    if ($p[0].Length -lt 100) { return $null }
    $ye = Ranks $p[0]; $yc = Ranks $p[1]; $n = $ye.Length
    $m = $n - $L
    $y = [double[]]::new($m); $own = [Collections.Generic.List[double[]]]::new(); $other = [Collections.Generic.List[double[]]]::new()
    for ($i = 0; $i -lt $m; $i++) { $y[$i] = $ye[$i + $L] }
    for ($lg = 1; $lg -le $L; $lg++) {
        $a = [double[]]::new($m); $b = [double[]]::new($m)
        for ($i = 0; $i -lt $m; $i++) { $a[$i] = $ye[$i + $L - $lg]; $b[$i] = $yc[$i + $L - $lg] }
        $own.Add($a); $other.Add($b)
    }
    $r = RSS $y $own
    $both = [Collections.Generic.List[double[]]]::new($own); $both.AddRange($other)
    $u = RSS $y $both
    [pscustomobject]@{ F = [math]::Round((($r - $u) / $L) / ($u / ($m - 2 * $L - 1)), 1); GainPct = [math]::Round(100 * ($r - $u) / $r, 2) }
}
function Partial($sa, $sb, $sc) {
    $times = @($sa.Keys | Where-Object { $sb.ContainsKey($_) -and $sc.ContainsKey($_) })
    if ($times.Count -lt 30) { return [double]::NaN }
    $x = Ranks ([double[]]($times | ForEach-Object { $sa[$_] })); $y = Ranks ([double[]]($times | ForEach-Object { $sb[$_] })); $z = Ranks ([double[]]($times | ForEach-Object { $sc[$_] }))
    $rxy = Pearson $x $y; $rxz = Pearson $x $z; $ryz = Pearson $y $z
    ($rxy - $rxz * $ryz) / [math]::Sqrt((1 - $rxz * $rxz) * (1 - $ryz * $ryz))
}
function F2($v) { if ($null -eq $v -or [double]::IsNaN($v)) { 'n/a' } else { $v.ToString('0.00', $inv) } }

# --- expansion of pairs with a suffix wildcard
# A List keeps each pair as one item (a pipeline with a single array output would be unrolled)
# pwsh -File passes "a~b,c~d" as one string: split on commas so several pairs work in both call styles
$Pairs = @($Pairs | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Controls = @($Controls | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$list = [Collections.Generic.List[object]]::new()
foreach ($pair in $Pairs) {
    if ($pair -notlike '*~*') { Write-Error "invalid pair (expected seriesA~seriesB): $pair" }
    $a, $b = $pair -split '~', 2
    if ($a -like '*|`*' -and $b -like '*|`*') {
        $pa = $a.TrimEnd('*'); $pb = $b.TrimEnd('*')
        foreach ($s in $series.Keys | Where-Object { $_.StartsWith($pa) } | Sort-Object) {
            $suf = $s.Substring($pa.Length); if ($series.ContainsKey($pb + $suf)) { $list.Add(@($s, ($pb + $suf), $suf)) }
        }
    } else { $list.Add(@($a, $b, '')) }
}
if ($list.Count -eq 0) {
    Write-Error ("no pair matched any series: " + ($Pairs -join ', ') + ". Run without -Pairs to list the series; with *, both sides need the same label suffix.")
}

foreach ($p in $list) {
    $na, $nb, $suf = $p
    if (-not $series.ContainsKey($na) -or -not $series.ContainsKey($nb)) { "== ${na} ~ ${nb}: series not found"; continue }
    $sa = $series[$na]; $sb = $series[$nb]
    $al = Align $sa $sb 0
    "== ${na} ~ ${nb}  (points in common: $($al[0].Length))"
    if ($al[0].Length -lt 30) { "   few instants in common: download the series with the same step and aligned start (prometheus-csv.sh already aligns)"; continue }
    "   Pearson=$(F2 (Pearson $al[0] $al[1]))  Spearman=$(F2 (Spearman $sa $sb 0))"
    "   lag (lag>0: ${nb} first): " + ((-$MaxLag..$MaxLag | ForEach-Object { "$($_):$(F2 (Spearman $sa $sb $_))" }) -join '  ')
    $g1 = Granger $sa $sb $GrangerLags; $g2 = Granger $sb $sa $GrangerLags
    if ($g1) { "   Granger: ${nb} -> ${na} F=$($g1.F) ($($g1.GainPct)%)  |  ${na} -> ${nb} F=$($g2.F) ($($g2.GainPct)%)" } else { "   Granger: not enough points (minimum 100)" }
    foreach ($c in $Controls) {
        $nc = $c + $(if ($suf) { '|' + $suf } else { '' })
        if ($series.ContainsKey($nc)) { "   partial without ${nc}: $(F2 (Partial $sa $sb $series[$nc]))" } else { "   partial without ${nc}: series not found" }
    }
}
