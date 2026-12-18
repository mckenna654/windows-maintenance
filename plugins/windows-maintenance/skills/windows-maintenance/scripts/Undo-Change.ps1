<#
.SYNOPSIS
    Lists or reverses changes recorded by Invoke-Change.ps1.
.DESCRIPTION
    -List shows undoable journal entries that have not been undone.
    -Id <id>[,<id>] reverses specific entries. -All reverses every outstanding entry (newest first).
    Dry run unless -Execute. Cleanups (deleted files) are not reversible and are not listed.
#>
[CmdletBinding()]
param(
    [switch]$List,
    [string[]]$Id = @(),
    [switch]$All,
    [switch]$Execute
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WinMaint.Common.ps1')
$isAdmin = Test-WMAdmin

$journal = @(Get-WMJournal)
foreach ($pending in $journal | Where-Object { $_.kind -eq 'pending' -and $_.id -notin $journal.pendingId }) {
    Write-Warning "Unconfirmed change $($pending.id) ($($pending.action)). Check current state and journal before recovery."
}
$undone = @{}; foreach ($e in $journal | Where-Object { $_.kind -eq 'undo' }) { $undone[$e.undoes] = $true }
$open = @($journal | Where-Object { $_.undoable -and -not $undone.ContainsKey($_.id) })

if ($List -or (-not $Id.Count -and -not $All)) {
    if (-not $open.Count) { Write-Output 'No outstanding reversible changes.'; return }
    $open | Sort-Object time -Descending | ForEach-Object { [pscustomobject]@{ id = $_.id; time = $_.time; kind = $_.kind; action = $_.action; name = $_.name } } | Format-Table -AutoSize | Out-String -Width 200
    return
}

$targets = if ($All) { $open } else { $open | Where-Object { ($Id -split ',') -contains $_.id } }
$targets = @($targets | Sort-Object time -Descending)
if (-not $targets.Count) { Write-Output 'Nothing matched.'; return }

$failed = 0
function Restore-Value($Path, $Name, $Value, $Type) {
    if ($null -ne $Value) {
        Set-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -Type $Type
    } elseif ((Get-Item -LiteralPath $Path).GetValueNames() -contains $Name) {
        Remove-ItemProperty -LiteralPath $Path -Name $Name
    }
    $actual = (Get-Item -LiteralPath $Path).GetValue($Name)
    if (($null -eq $actual) -ne ($null -eq $Value) -or ($actual -join ',') -ne ($Value -join ',')) { throw 'Registry verification failed' }
}

foreach ($e in $targets) {
    $desc = "$($e.kind) $($e.action) $($e.name)"
    if (-not $Execute) { Write-Output "UNDO_PLAN: [$($e.id)] would reverse $desc"; continue }
    try {
        switch ($e.kind) {
            'startup-approved' {
                if ($e.approvedKey -like 'HKLM:*' -and -not $isAdmin) { throw 'ELEVATION_REQUIRED' }
                if ($e.approvedKey -notmatch '^HK(CU|LM):\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\(Run|Run32|StartupFolder)$') { throw 'Unexpected startup key' }
                $previous = $null
                if ($e.previousBase64) { $previous = [Convert]::FromBase64String($e.previousBase64) }
                Restore-Value $e.approvedKey $e.name $previous Binary
            }
            'startup-task' {
                if (-not $isAdmin) { throw 'ELEVATION_REQUIRED' }
                if ($e.previousState -eq 'Disabled') { Disable-ScheduledTask -TaskPath $e.taskPath -TaskName $e.name | Out-Null } else { Enable-ScheduledTask -TaskPath $e.taskPath -TaskName $e.name | Out-Null }
                $task = Get-ScheduledTask -TaskPath $e.taskPath -TaskName $e.name
                if (!$task -or (($task.State -eq 'Disabled') -ne ($e.previousState -eq 'Disabled'))) { throw 'Task verification failed' }
            }
            'service' {
                if (-not $isAdmin) { throw 'ELEVATION_REQUIRED' }
                if ($e.previousDelayed) { & sc.exe config "$($e.name)" start= delayed-auto | Out-Null; if ($LASTEXITCODE) { throw "sc.exe exit $LASTEXITCODE" } }
                else { Set-Service -Name $e.name -StartupType Automatic }
                $svc = Get-CimInstance Win32_Service | Where-Object Name -eq $e.name
                if ($svc.StartMode -ne 'Auto' -or [bool]$svc.DelayedAutoStart -ne [bool]$e.previousDelayed) { throw 'Service verification failed' }
            }
            'powerplan'  {
                $guid = [guid]$e.previousGuid
                powercfg /setactive $guid
                if ($LASTEXITCODE) { throw "powercfg exit $LASTEXITCODE" }
                $current = powercfg /getactivescheme | Out-String
                if ($LASTEXITCODE -or $current -notmatch "$guid") { throw 'Power plan verification failed' }
            }
            'gamemode' {
                Restore-Value 'HKCU:\Software\Microsoft\GameBar' AutoGameModeEnabled $e.previous DWord
            }
            'appx' {
                $manifest = if ($e.installLocation) { Join-Path $e.installLocation 'AppxManifest.xml' } else { $null }
                if ($manifest -and (Test-Path -LiteralPath $manifest)) { Add-AppxPackage -Register $manifest -DisableDevelopmentMode -ErrorAction Stop }
                else { throw "package files are gone; reinstall '$($e.name)' from the Microsoft Store (search its name) or: winget search `"$($e.name)`" --source msstore" }
                if (!(Get-AppxPackage -Name $e.name | Where-Object PackageFamilyName -eq $e.packageFamilyName)) { throw 'App verification failed' }
            }
            default { throw "unknown kind $($e.kind)" }
        }
        [void](Write-WMJournal @{ kind = 'undo'; undoes = $e.id; name = $e.name; undoable = $false })
        Write-Output "UNDONE: [$($e.id)] $desc"
    } catch {
        $failed++
        Write-Output "UNDO_FAILED: [$($e.id)] $desc - $($_.Exception.Message)"
    }
}

if ($failed) { exit 1 }
