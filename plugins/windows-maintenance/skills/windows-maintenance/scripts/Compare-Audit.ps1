<#
.SYNOPSIS
    Builds the before-and-after maintenance report from two audit snapshots.
.DESCRIPTION
    Defaults to the two most recent audit JSON files. Includes the journal of changes and
    cleanups made between the two audits. Writes reports\maintenance-report-<ts>.md.
#>
[CmdletBinding()]
param([string]$Before, [string]$After)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WinMaint.Common.ps1')
$dataDir = Initialize-WMDataDir

if (-not $Before -or -not $After) {
    $all = @(Get-ChildItem -LiteralPath (Join-Path $dataDir 'reports') -Filter 'audit-*.json' | Sort-Object LastWriteTime)
    if ($all.Count -lt 2) { Write-Output 'Need two audit snapshots (run Invoke-Audit.ps1 before and after).'; exit 1 }
    if (-not $After) { $After = $all[-1].FullName }
    if (-not $Before) { $Before = $all[-2].FullName }
}
$b = Get-Content -LiteralPath $Before -Raw -Encoding UTF8 | ConvertFrom-Json
$a = Get-Content -LiteralPath $After -Raw -Encoding UTF8 | ConvertFrom-Json

$md = New-Object System.Text.StringBuilder
function L([string]$s = '') { [void]$md.AppendLine($s) }
function Delta([double]$v) { if ($v -ge 0) { "+$(Format-WMBytes $v)" } else { "-$(Format-WMBytes ([math]::Abs($v)))" } }

L '# Windows maintenance report - before and after'
L ''
L "- Before: $($b.startedAt) ($($b.mode)$(if ($b.label) { ", $($b.label)" }))"
L "- After: $($a.startedAt) ($($a.mode)$(if ($a.label) { ", $($a.label)" }))"
L ''

L '## Free space'
L '| Drive | Before | After | Change |'
L '|---|---|---|---|'
foreach ($p in $a.driveFree.PSObject.Properties) {
    $bv = $b.driveFree.($p.Name)
    if ($null -ne $bv) { L "| $($p.Name) | $(Format-WMBytes $bv) | $(Format-WMBytes $p.Value) | $(Delta ([double]$p.Value - [double]$bv)) |" }
}
L ''

if ($b.cleanup -and $a.cleanup) {
    L '## Cleanup targets'
    L '| Target | Before | After | Change |'
    L '|---|---|---|---|'
    $bt = @{}; foreach ($t in $b.cleanup.targets) { $bt[$t.id] = $t }
    foreach ($t in $a.cleanup.targets) {
        $o = $bt[$t.id]; if (-not $o) { continue }
        if ($o.totalBytes -eq 0 -and $t.totalBytes -eq 0) { continue }
        L "| $($t.label) | $(Format-WMBytes $o.totalBytes) | $(Format-WMBytes $t.totalBytes) | $(Delta ([double]$t.totalBytes - [double]$o.totalBytes)) |"
    }
    L ''
}

if ('startup' -notin $a.incomplete -and $b.startup -and $a.startup) {
    L "## Startup: $($b.startup.enabledCount) -> $($a.startup.enabledCount) enabled"
    $bs = @{}; foreach ($i in $b.startup.items) { $bs["$($i.source)|$($i.name)"] = $i }
    foreach ($i in $a.startup.items) { $o = $bs["$($i.source)|$($i.name)"]; if ($o -and $o.enabled -ne $i.enabled) { L "- $($i.name) ($($i.source)): $(if ($i.enabled) { 'enabled' } else { 'disabled' })" } }
    L ''
}
if ('services' -notin $a.incomplete -and $b.services -and $a.services) {
    L "## Services: $($b.services.autoStartCount) -> $($a.services.autoStartCount) automatic"
    $bsv = @{}; foreach ($s in $b.services.items) { $bsv[$s.name] = $s }
    foreach ($s in $a.services.items) { $o = $bsv[$s.name]; if ($o -and $o.startMode -ne $s.startMode) { L "- $($s.displayName): $($o.startMode) -> $($s.startMode)" } }
    # Third-party services that were automatic and are no longer listed have left Auto (e.g. set to Manual).
    $asv = @{}; foreach ($s in $a.services.items) { $asv[$s.name] = $s }
    foreach ($s in $b.services.items) { if ($s.class -eq 'third-party-auto' -and -not $asv.ContainsKey($s.name)) { L "- $($s.displayName): $($s.startMode) -> no longer automatic" } }
    L ''
}
if ('apps' -notin $a.incomplete -and $b.apps -and $a.apps) {
    $removed = @($b.apps.appxCandidates | Where-Object { $n = $_.name; -not @($a.apps.appxCandidates | Where-Object { $_.name -eq $n }).Count })
    L "## Store apps: $($b.apps.appxInstalledCount) -> $($a.apps.appxInstalledCount)"
    foreach ($r in $removed) { L "- Removed: $($r.label) ($($r.name))" }
    L ''
}
if ($b.gaming -and $a.gaming) {
    L '## Gaming settings'
    foreach ($k in 'gameMode', 'hardwareGpuScheduling', 'windowedGameOptimizations') { if ("$($b.gaming.$k)" -ne "$($a.gaming.$k)") { L "- $k : $($b.gaming.$k) -> $($a.gaming.$k)" } }
    if ($b.gaming.powerPlan.activeName -ne $a.gaming.powerPlan.activeName) { L "- Power plan: $($b.gaming.powerPlan.activeName) -> $($a.gaming.powerPlan.activeName)" }
    L ''
}

# Only compare findings from sections both audits ran; otherwise "not checked" would look "resolved".
$common = @($b.sections | Where-Object {
    $_ -in $a.sections -and $_ -notin $a.incomplete -and $_ -notin $b.incomplete -and
    $null -ne $a.$_ -and $null -ne $b.$_ -and $a.schemaVersion -eq 2 -and $b.schemaVersion -eq 2
})
$bf = @($b.findings | Where-Object { $_.section -in $common })
$af = @($a.findings | Where-Object { $_.section -in $common })
$sev = { param($x) @{ high = @($x | Where-Object severity -eq 'high').Count; medium = @($x | Where-Object severity -eq 'medium').Count; total = @($x).Count } }
$sb = & $sev $bf; $sa = & $sev $af
L "## Findings in sections both audits checked ($($common -join ', ')): $($sb.total) -> $($sa.total) (high $($sb.high) -> $($sa.high), medium $($sb.medium) -> $($sa.medium))"
$newById = @{}
foreach ($f in $af) { $newById[$f.checkId] = $f }
foreach ($f in $bf) {
    $now = $newById[$f.checkId]
    if (!$now) { L "- No longer detected: $($f.title)" }
    elseif ($now.title -ne $f.title -or $now.severity -ne $f.severity) { L "- Still present: $($f.title) -> $($now.title)" }
}
foreach ($f in $af | Where-Object { $_.checkId -notin $bf.checkId }) { L "- New: $($f.title)" }
$skipped = @($b.sections | Where-Object { $_ -notin $common })
if ($skipped.Count) { L "- Not comparable (missing, incomplete or legacy): $($skipped -join ', ')" }
L ''

$from = [datetime]$b.finishedAt; $to = [datetime]$a.startedAt
$acts = @(Get-WMJournal | Where-Object { $_.kind -ne 'pending' -and $_.time -and ([datetime]$_.time) -ge $from -and ([datetime]$_.time) -le $to })
L "## Actions taken between audits ($($acts.Count))"
foreach ($e in $acts) {
    $what = switch ($e.kind) {
        'clean' { "Cleaned $($e.target): $(Format-WMBytes $e.freedBytes)" }
        'backup' { "Configuration backup: $($e.path)" }
        'restore-point' { "Restore point #$($e.sequence): $($e.description)" }
        'undo' { "Undid change $($e.undoes) ($($e.name))" }
        default { "$($e.action) $($e.name) (journal id $($e.id))" }
    }
    L "- $(([datetime]$e.time).ToString('yyyy-MM-dd HH:mm')) - $what"
}
L ''
L 'Reversible changes can be listed with `Undo-Change.ps1 -List`.'

$out = Join-Path $dataDir ("reports\maintenance-report-$(Get-WMTimestamp).md")
$md.ToString() | Set-Content -LiteralPath $out -Encoding UTF8
Write-Output $md.ToString()
Write-Output "REPORT_MD: $out"
