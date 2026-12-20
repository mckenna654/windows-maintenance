# Read-only diagnostics. Discovery results never become cleanup targets.
function Get-WMExplorer([string[]]$Roots, [int]$Seconds = 25, [int]$MaxItems = 30000) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $seen = @{}
    $folders = @{}
    $candidates = @{}
    $installers = @()
    $pending = New-Object 'System.Collections.Generic.Queue[object]'
    $skipped = 0
    $count = 0
    foreach ($root in $Roots) {
        if (!$root -or ![WinMaint.Fs]::SafePath($root)) { $skipped++; continue }
        $pending.Enqueue(@{ dir = [IO.DirectoryInfo]::new($root); bucket = $null })
    }
    while ($pending.Count -and $count -lt $MaxItems -and $timer.Elapsed.TotalSeconds -lt $Seconds) {
        $node = $pending.Dequeue()
        if ($seen.ContainsKey($node.dir.FullName)) { continue }
        $seen[$node.dir.FullName] = $true
        try {
            foreach ($file in $node.dir.EnumerateFileSystemInfos()) {
                if (++$count -gt $MaxItems -or $timer.Elapsed.TotalSeconds -ge $Seconds) { break }
                if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { $skipped++; continue }
                if ($file -is [IO.DirectoryInfo]) {
                    $bucket = if ($node.bucket) { $node.bucket } else { $file.FullName }
                    $pending.Enqueue(@{ dir=$file; bucket=$bucket })
                    continue
                }
                $size = $file.Length
                $bucket = if ($node.bucket) { $node.bucket } else { $node.dir.FullName }
                $folders[$bucket] += $size
                if ($size -ge 10MB) {
                    $key = "$size|$($file.Name)"
                    if (!$candidates.ContainsKey($key)) { $candidates[$key] = New-Object System.Collections.Generic.List[string] }
                    $candidates[$key].Add($file.FullName)
                }
                if ($file.Extension -in '.msi','.msix','.exe' -and $file.LastWriteTimeUtc -lt [datetime]::UtcNow.AddDays(-90) -and $file.Name -match 'setup|instal|\.msi') {
                    $installers += [pscustomobject]@{ path=$file.FullName; bytes=$size }
                }
            }
        } catch { $skipped++ }
    }
    [ordered]@{
        partial = ($skipped -gt 0 -or $count -ge $MaxItems -or $timer.Elapsed.TotalSeconds -ge $Seconds)
        inspected = $count
        largest = @($folders.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 12 | ForEach-Object { [pscustomobject]@{ path=$_.Key; bytes=$_.Value } })
        duplicates = @($candidates.Values | Where-Object { $_.Count -gt 1 } | Select-Object -First 10 | ForEach-Object { [pscustomobject]@{ paths=@($_ | Select-Object -First 5) } })
        oldInstallers = @($installers | Sort-Object bytes -Descending | Select-Object -First 10)
    }
}

function Get-WMStreaming($Gaming) {
    $processes = @(Get-Process | ForEach-Object ProcessName)
    $services = @(Get-Service -ErrorAction SilentlyContinue | Where-Object Name -match '^(Sunshine|Apollo)')
    $apps = foreach ($app in 'Sunshine','Apollo','Moonlight') {
        $svc = @($services | Where-Object Name -like "$app*")
        $active = ($processes -contains $app -or $svc.Status -contains 'Running')
        $status = if ($active) { 'Running' } elseif ($svc.Count -or $Gaming.software.$app) { 'Detected, idle' } else { 'Not detected' }
        "$app | $status"
    }
    $display = @($Gaming.gpus | Where-Object name -match 'Virtual Display|IddSample|Mtt|Parsec|SudoMaker|Sunshine')
    $links = @($Gaming.network | ForEach-Object { "$($_.name) | $($_.linkSpeed) $($_.media)" })
    [ordered]@{
        apps = @($apps)
        displays = @($display | ForEach-Object { "$($_.name) | $($_.status) $($_.resolution) $($_.refreshHz) Hz" })
        links = $links
        hostRunning = ($processes -contains 'Sunshine' -or $processes -contains 'Apollo' -or $services.Status -contains 'Running')
    }
}

function Get-WMReadiness($Snapshot) {
    $rows = @()
    $perf = $Snapshot.performance
    if ($perf) {
        $rows += "Memory in use | $($perf.memory.usedPct)%"
        $rows += @($perf.topCpu | Where-Object { $_.name -notin 'Idle','System','powershell','pwsh' } | Select-Object -First 3 | ForEach-Object { "CPU | $($_.name) $($_.cpuPct)%" })
    }
    if ($Snapshot.health) {
        $restart = if ($Snapshot.health.pendingReboot.Count) { 'Pending' } else { 'None detected' }
        $rows += "Restart | $restart"
    }
    if ($Snapshot.gaming) {
        $rows += "Game Mode | $($Snapshot.gaming.gameMode)"
        $rows += @($Snapshot.gaming.gpus | Where-Object refreshHz | ForEach-Object { "$($_.name) | $($_.resolution) at $($_.refreshHz) Hz" })
    }
    $rows
}
