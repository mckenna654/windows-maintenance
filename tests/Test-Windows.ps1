$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$scripts = Join-Path $root 'plugins/windows-maintenance/skills/windows-maintenance/scripts'
function Assert-True($Ok, $Message) { if (!$Ok) { throw $Message } }
foreach ($file in Get-ChildItem $root -Recurse -Filter *.ps1) {
    $errs = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errs)
    Assert-True (!$errs.Count) "$file $errs"
}
$work = Join-Path $(if ($IsMacOS) { "/private/tmp" } else { [IO.Path]::GetTempPath() }) ([guid]::NewGuid().ToString())
$oldLocal = $env:LOCALAPPDATA
$oldTemp = $env:TEMP
$env:LOCALAPPDATA = $work
$env:TEMP = Join-Path $work 'temp'
$win = $env:OS -eq 'Windows_NT'
try {
    $null = New-Item -ItemType Directory $env:TEMP -Force
    . "$scripts/WinMaint.Common.ps1"
    $data = Initialize-WMDataDir
    $catalog = Get-WMConfig clean-targets
    Assert-True (@($catalog.targets.id | Sort-Object -Unique).Count -eq $catalog.targets.Count) 'Duplicate target ID'
    $policy = Get-WMProtection
    Assert-True (Test-WMMatchAny 'GamingServices' $policy.protectedServicePatterns) 'Gaming service'
    Assert-True (Test-WMMatchAny 'Microsoft.WindowsStore' $policy.protectedAppxPatterns) 'Store'
    Assert-True (Get-WMTargetBlock ($catalog.targets | Where-Object id -eq 'minidumps') 'unknown') 'Unknown history'
    $tmp = $env:TEMP
    foreach ($file in 'old.tmp','Cookies','key.pem','young.tmp','chocolatey/skip','saves/keep') {
        $item = New-Item -Path (Join-Path $tmp $file) -ItemType File -Force
        [IO.File]::WriteAllText($item.FullName,'1234')
        if ($file -ne 'young.tmp') { [IO.File]::SetLastWriteTimeUtc($item.FullName,[datetime]::UtcNow.AddDays(-5)) }
    }
    $extra = $catalog.targets[0].excludeNames
    $m = Measure-WMPath $tmp 3 10 $extra
    Assert-True ($m.EligibleBytes -eq 4) "Dry run estimate $($m.EligibleBytes)"
    Assert-True (Test-Path "$tmp/old.tmp") 'Measurement deleted data'
    if ($win) {
        Assert-True (Test-WMCleanRoot "$env:USERPROFILE\Documents") 'Documents'
        $outside = Join-Path $work 'outside'
        $null = New-Item -ItemType Directory "$outside/Cache" -Force
        $link = Join-Path $tmp 'link'
        $null = New-Item -ItemType Junction -Path $link -Target $outside
        try {
            Assert-True (Test-WMCleanRoot "$link\Cache") 'Redirected ancestor'
            Assert-True ((Measure-WMPath "$link\Cache").Errors -gt 0) 'Redirected measurement'
            function Get-WinEvent { throw 'Mock log unavailable' }
            $null = & "$scripts/Invoke-Clean.ps1" -Targets 'user-temp,minidumps,recycle-bin,not-a-target'
            $result = Get-ChildItem "$data/results" | Get-Content -Raw | ConvertFrom-Json
            Assert-True ($result.estimatedBytes -eq 4 -and !$result.executed -and (Test-Path "$tmp/old.tmp")) 'Dry run'
            Assert-True ($result.targets.status -contains 'refused-tier3' -and $result.targets.status -contains 'refused-unknown') 'Tier controls'
            $r = Remove-WMContents $tmp 3 $extra
            Assert-True ($r.DeletedBytes -eq 4 -and !(Test-Path "$tmp/old.tmp")) 'Deletion mismatch'
        } finally { [IO.Directory]::Delete($link) }
        function Get-CimInstance { throw 'Mock export failure' }
        $caught = $false
        try { & "$scripts/Backup-State.ps1" -Required services.csv } catch { $caught = $_.Exception.Message -like '*Incomplete backup*' }
        Assert-True $caught 'Backup did not stop'
        $id = Write-WMJournal @{ kind='powerplan'; previousGuid=[guid]::NewGuid().ToString(); undoable=$true }
        function powercfg { $global:LASTEXITCODE = 0; 'different plan' }
        $failure = & "$scripts/Undo-Change.ps1" -Id $id -Execute
        Assert-True ($failure -like 'UNDO_FAILED*') 'Failed undo reported success'
        Assert-True (!(Get-WMJournal | Where-Object undoes -eq $id)) 'Failed undo closed'
        $global:LASTEXITCODE = 0
    }
    '{"targets":["user-temp"],"apps":["My.App"],"startup":["Test"],"services":["MySvc"]}' | Set-Content "$data/protect.json"
    $script:WM_Protected = $null
    Assert-True (Get-WMTargetBlock $catalog.targets[0] $null) 'User exclusions'
    Assert-True (Test-WMMatchAny 'My.App' (Get-WMProtection).protectedAppxPatterns) 'Personal protection'
    $fixture = @{ schemaVersion=2; sections=@('health'); health=@{bugChecks=@()}; findings=@(@{checkId='bsod';section='health';area='health';severity='high';title='3 blue screens'}); startedAt='2025-01-01'; finishedAt='2025-01-02'; driveFree=@{'C:'=123} }
    $fixture | ConvertTo-Json -Depth 6 | Set-Content "$work/b.json"
    $fixture.findings[0].title = '2 blue screens'
    $fixture | ConvertTo-Json -Depth 6 | Set-Content "$work/a.json"
    $report = & "$scripts/Compare-Audit.ps1" -Before "$work/b.json" -After "$work/a.json" | Out-String
    Assert-True ($report -match 'Still present: 3 blue screens -> 2 blue screens') 'Finding ID comparison'
    $fixture.incomplete = @('health')
    $fixture.findings = @()
    $fixture | ConvertTo-Json -Depth 6 | Set-Content "$work/a.json"
    $report = & "$scripts/Compare-Audit.ps1" -Before "$work/b.json" -After "$work/a.json" | Out-String
    Assert-True ($report -notmatch 'No longer detected' -and $report -match 'Not comparable') 'Incomplete comparison'
    . "$scripts/WinMaint.Diagnostics.ps1"
    . "$scripts/WinMaint.Dashboard.ps1"
    foreach ($dir in 'one','two') {
        $file = New-Item -ItemType File -Path "$tmp/$dir/setup.exe" -Force
        $handle = $file.OpenWrite()
        $handle.SetLength(11MB)
        $handle.Dispose()
        [IO.File]::SetLastWriteTimeUtc($file.FullName,[datetime]::UtcNow.AddDays(-100))
    }
    $scan = Get-WMExplorer @($tmp)
    Assert-True ($scan.duplicates.Count -eq 1 -and $scan.oldInstallers.Count -eq 2 -and $scan.largest.Count -ge 2) 'Explorer'
    $fixture.findings = @(@{severity='high';title='<script>private-machine</script>';detail='C:\Users\private-user';area='health'})
    $fixture.profile = 'General'
    $fixture.mode = 'Audit'
    $fixture.explorer = $scan
    $saved = $fixture.Clone()
    $saved.startedAt = '2024-12-31'
    $saved | ConvertTo-Json -Depth 8 | Set-Content "$data/reports/audit-last.json"
    $saved.profile = 'Gaming'
    $saved | ConvertTo-Json -Depth 8 | Set-Content "$data/reports/audit-other.json"
    $history = @(Get-WMHistory $fixture "$data/reports")
    Assert-True ($history.Count -eq 2 -and $history[1].profile -eq 'General') 'History filtering'
    $full = New-WMDashboard $fixture @($fixture)
    Assert-True ($full.Contains('&lt;script&gt;') -and !$full.Contains('<script>') -and $full.Contains('setup.exe')) 'HTML encoding'
    $share = New-WMDashboard $fixture @() -Privacy
    Assert-True ($share -notmatch 'private-|Users|setup.exe' -and $share.Contains('<strong>1</strong>')) 'Privacy'
    if ($win) {
        $preview = & "$scripts/Set-AuditSchedule.ps1" -Action Enable
        Assert-True ($preview -like 'Would schedule*') 'Schedule preview'
        $off = & "$scripts/Set-AuditSchedule.ps1" -Action Disable
        Assert-True ($off -like 'Would unregister*') 'Schedule disable preview'
        # Use a disposable profile and a standard read-only audit. No reports leave the runner.
        Remove-Item Function:\Get-CimInstance,Function:\powercfg,Function:\Get-WinEvent
        $tested = 0
        foreach ($mode in 'Explore','Ready','Streaming','Audit','Clean') {
            Write-Host "Checking $mode"
            $tested++
            $out = & "$scripts/Invoke-Audit.ps1" -Mode $mode -ExploreRoots $tmp -Quiet -SampleSeconds 1
            $file = ($out | Where-Object { $_ -like 'AUDIT_JSON:*' }) -replace '^AUDIT_JSON: ',''
            Assert-True ($file -and (Test-Path $file)) "No snapshot in $mode"
            $snapshot = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($section in $snapshot.sections) {
                if ($null -eq $snapshot.$section) { throw "Section $section failed in $mode. $($snapshot.errors -join ' / ')" }
            }
            if ($mode -eq 'Explore') { Assert-True ($snapshot.explorer.duplicates.Count -eq 1) 'Explorer snapshot' }
        }
        Assert-True ($tested -eq 5) 'Missing audit tests'
        $out = & "$scripts/Invoke-Audit.ps1" -Mode Explore -ExploreRoots $tmp -Quiet -Privacy
        Assert-True ($out -like 'SHARE_HTML:*' -and $out -notlike '*AUDIT_JSON:*') 'Share-only export'
    }
    Write-Output "Checks passed on $($PSVersionTable.PSVersion) (Windows = $win)"
} finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:TEMP = $oldTemp
    Remove-Item -LiteralPath $work -Recurse -Force
}
