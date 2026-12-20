# Offline, script-free dashboard. The share view only renders fixed labels and counts.
function Get-WMHistory($Audit, $Directory) {
    $rows = @($Audit)
    $recent = Get-ChildItem -LiteralPath $Directory -Filter 'audit-*.json' -File |
        Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 60
    foreach ($file in $recent) {
        if ($rows.Count -ge 8) { break }
        try {
            if ($file.Length -gt 16MB -or ![WinMaint.Fs]::SafePath($file.FullName)) { continue }
            $old = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($old.schemaVersion -eq 2 -and $old.mode -eq $Audit.mode -and $old.profile -eq $Audit.profile -and
                $old.system.computerName -eq $Audit.system.computerName -and [datetime]$old.startedAt -lt [datetime]$Audit.startedAt) {
                $rows += $old
            }
        } catch { continue }
    }
    $rows
}

function New-WMDashboard($Audit, [array]$History, [switch]$Privacy) {
    function ConvertTo-WMHtml($Text) { [Net.WebUtility]::HtmlEncode([string]$Text) }
    $html = [Text.StringBuilder]::new()
    function Write-Markup([string]$Markup) { [void]$html.AppendLine($Markup) }
    function Write-Panel($Title, $Items) {
        if (!$Items) { return }
        Write-Markup "<section><h2>$(ConvertTo-WMHtml $Title)</h2><ul>"
        foreach ($item in $Items) { Write-Markup "<li>$(ConvertTo-WMHtml $item)</li>" }
        Write-Markup '</ul></section>'
    }
    Write-Markup @'
<!doctype html><html lang="en-AU"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>Windows maintenance | PC health</title>
<style>
*{box-sizing:border-box}body{margin:auto;padding:4vw 5vw;max-width:1180px;background:#f3f6f9;color:#162a40;font:16px/1.55 "Segoe UI",sans-serif}
header{background:#10283f;color:white;padding:28px 32px;border-radius:18px}
small,b{font-size:12px;letter-spacing:.1em;text-transform:uppercase;font-weight:700}
small{color:#7de4d4}h1{font-size:clamp(30px,5vw,46px);line-height:1.12;letter-spacing:-.04em;margin:10px 0}
h2{font-size:20px;margin:0 0 12px}p{margin:4px 0;color:#506478}header p{color:#c2d6e8}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(125px,1fr));gap:12px}
section,article{margin-top:16px;padding:22px;background:white;border-radius:14px;border:1px solid #dce5ee;overflow-wrap:anywhere}
section{overflow:auto}article{border-top:4px solid}strong{font-size:32px;display:block}
.high{color:#aa3040}.medium{color:#895009}.low{color:#096c67}.info{color:#345e99}
details{padding:13px 0;border-top:1px solid #e3ebf1}summary{cursor:pointer;font-weight:600}
summary b{display:inline-block;min-width:76px}table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
td,th{padding:10px;text-align:left;border-bottom:1px solid #e3ebf1;white-space:nowrap}th{color:#506478;font-size:13px}
meter{width:100%;height:18px;accent-color:#08766a}ul{margin:0;padding-left:21px}li{padding:3px}
@media print{body{padding:0}section,article{break-inside:avoid}}
</style></head><body><header><small>Windows maintenance</small><h1>PC health</h1>
'@
    if ($Privacy) { Write-Markup '<p>Share copy &middot; Summary counts only</p>' }
    else { Write-Markup "<p>$(ConvertTo-WMHtml $Audit.profile) &middot; $(ConvertTo-WMHtml $Audit.mode) &middot; $(([datetime]$Audit.startedAt).ToString('dd MMM yyyy HH:mm')) &middot; Local report</p>" }
    Write-Markup '</header><div class="grid">'
    foreach ($level in 'high','medium','low','info') {
        $n = @($Audit.findings | Where-Object severity -eq $level).Count
        Write-Markup "<article class='$level'><b>$level</b><strong>$n</strong></article>"
    }
    Write-Markup '</div>'
    $missing = @($Audit.incomplete | Sort-Object -Unique)
    if ($missing.Count) { Write-Markup "<section><h2 class='medium'>$($missing.Count) incomplete sections</h2><p>Missing checks may hide issues.</p></section>" }
    if ($Privacy) {
        Write-Markup '<section><h2>Findings by area</h2><table><tr><th>Area</th><th>Findings</th></tr>'
        foreach ($area in 'storage','cleanup','gaming','streaming','performance','startup','services','apps','dev','network','drivers','updates','health','security','laptop') {
            $n = @($Audit.findings | Where-Object area -eq $area).Count
            if ($n) { Write-Markup "<tr><td>$area</td><td>$n</td></tr>" }
        }
        Write-Markup '</table><p>Device details, names, paths and history omitted.</p></section></body></html>'
        return $html.ToString()
    }
    Write-Panel 'Checks to revisit' ($missing + @($Audit.errors))
    if ($Audit.readiness) { Write-Panel 'Before you play' $Audit.readiness }
    Write-Markup '<section><h2>Findings &amp; next steps</h2>'
    if (!$Audit.findings.Count) { Write-Markup '<p>No findings from the completed checks.</p>' }
    foreach ($f in $Audit.findings) {
        $level = ConvertTo-WMHtml $f.severity
        $open = if ($level -in 'high','medium') { 'open' } else { '' }
        Write-Markup "<details $open><summary><b class='$level'>$level</b> $(ConvertTo-WMHtml $f.title)</summary><p>$(ConvertTo-WMHtml $f.detail)</p>$(ConvertTo-WMHtml $f.recommendation)</details>"
    }
    Write-Markup '</section>'
    if ($Audit.storage) {
        Write-Markup '<section><h2>Storage</h2>'
        foreach ($v in $Audit.storage.volumes) {
            $used = [int](100-$v.freePct)
            Write-Markup "$(ConvertTo-WMHtml $v.drive) &middot; $(Format-WMBytes $v.freeBytes) free of $(Format-WMBytes $v.sizeBytes)<meter min='0' max='100' value='$used'>$used% used</meter>"
        }
        if ($Audit.cleanup) { Write-Markup "<p>Estimated recovery &middot; Tier 1 $(Format-WMBytes $Audit.cleanup.estimatedTier1Bytes) &middot; Tier 2 $(Format-WMBytes $Audit.cleanup.estimatedTier2Bytes)</p>" }
        Write-Markup '</section>'
    }
    if ($Audit.streaming) {
        Write-Panel 'Streaming apps' $Audit.streaming.apps
        Write-Panel 'Active network links' $Audit.streaming.links
        Write-Panel 'Virtual displays' $Audit.streaming.displays
    }
    if ($Audit.laptop) { Write-Panel 'Battery' $Audit.laptop.summary }
    if ($Audit.explorer) {
        $suffix = if ($Audit.explorer.partial) { ' (partial scan)' } else { '' }
        Write-Panel "Largest folders$suffix" @($Audit.explorer.largest | ForEach-Object { "$(Format-WMBytes $_.bytes) | $($_.path)" })
        Write-Panel 'Possible duplicates (same name and size only)' @($Audit.explorer.duplicates | ForEach-Object { $_.paths -join ' / ' })
        Write-Panel 'Older installers for review' @($Audit.explorer.oldInstallers | ForEach-Object { $_.path })
        Write-Panel 'Possible installation leftovers' $Audit.explorer.leftovers
    }
    Write-Markup '<section><h2>Recent checks</h2><p>Same profile and mode, newest first. A dash means unavailable. Crash counts cover the preceding 14 days.</p><table><tr><th>Date</th><th>Free by drive</th><th>Startup apps</th><th>Blue screens</th><th>App crashes</th><th>High priority</th></tr>'
    foreach ($row in $History) {
        $free = @($row.storage.volumes | Where-Object { $_ } | ForEach-Object { "$($_.drive) $(Format-WMBytes $_.freeBytes)" }) -join ' / '
        if (!$free) { $free = '-' }
        $startup = if ($row.startup -and 'startup' -notin $row.incomplete) { $row.startup.enabledCount } else { '-' }
        $bsod = $crashes = '-'
        if ($row.health -and 'health' -notin $row.incomplete) { $bsod = $row.health.bugChecks.Count; $crashes = $row.health.appCrashCount }
        $hi = @($row.findings | Where-Object severity -eq high).Count
        Write-Markup "<tr><td>$(([datetime]$row.startedAt).ToString('dd MMM HH:mm'))</td><td>$(ConvertTo-WMHtml $free)</td><td>$(ConvertTo-WMHtml $startup)</td><td>$(ConvertTo-WMHtml $bsod)</td><td>$(ConvertTo-WMHtml $crashes)</td><td>$hi</td></tr>"
    }
    Write-Markup '</table></section></body></html>'
    $html.ToString()
}
