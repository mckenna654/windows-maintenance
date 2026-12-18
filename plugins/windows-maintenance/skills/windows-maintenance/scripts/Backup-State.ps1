<#
.SYNOPSIS
    Snapshots the configuration this skill can change, before any change is applied.
.DESCRIPTION
    Read-only with respect to the system: exports registry keys, service start types, Store
    apps, programs, non-Microsoft scheduled tasks and the active power plan into
    %LOCALAPPDATA%\WindowsMaintenance\backups\<timestamp>. Works without elevation
    (HKLM keys are read-only exports).
#>
[CmdletBinding()]
param([string]$Reason = 'pre-change backup', [string[]]$Required = @())
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WinMaint.Common.ps1')

$dir = Join-Path (Initialize-WMDataDir) ("backups\" + (Get-WMTimestamp))
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$done = New-Object System.Collections.Generic.List[string]

$regs = [ordered]@{
    'hkcu-run.reg'               = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run'
    'hkcu-startupapproved.reg'   = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    'hklm-run.reg'               = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run'
    'hklm-run32.reg'             = 'HKLM\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    'hklm-startupapproved.reg'   = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    'hkcu-gamebar.reg'           = 'HKCU\Software\Microsoft\GameBar'
    'hkcu-gamedvr.reg'           = 'HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR'
    'hkcu-directx-userprefs.reg' = 'HKCU\Software\Microsoft\DirectX\UserGpuPreferences'
}
$failed = @()
$absent = @()
function Save-Export([string]$File, [scriptblock]$Export) {
    if ($Required.Count -and $File -notin $Required) { return }
    $destination = Join-Path $dir $File
    try {
        & $Export $destination
        if ((Get-Item -LiteralPath $destination -ErrorAction Stop).Length -le 0) { throw 'Empty export' }
        $done.Add($File)
    } catch {
        $script:failed += $File
        Write-Warning "Could not back up $File. $($_.Exception.Message)"
    }
}

foreach ($f in $regs.Keys) {
    if ($Required.Count -and $f -notin $Required) { continue }
    $key = $regs[$f] -replace '^HK(CU|LM)\\', 'HK$1:\'
    if (!(Test-Path -LiteralPath $key)) { $absent += $f; continue }
    Save-Export $f {
        param($path)
        & reg.exe export $regs[$f] $path /y 2>$null | Out-Null
        if ($LASTEXITCODE) { throw "Registry export failed ($LASTEXITCODE)" }
    }
}
Save-Export 'services.csv' {
    param($path)
    Get-CimInstance Win32_Service | Select-Object Name, DisplayName, StartMode, DelayedAutoStart, State, PathName |
        Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
}
Save-Export 'appx-packages.csv' {
    param($path)
    Get-AppxPackage | Select-Object Name, PackageFullName, PackageFamilyName, Version, IsFramework, NonRemovable, InstallLocation |
        Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
}
Save-Export 'programs.csv' {
    param($path)
    Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object DisplayName | Select-Object DisplayName, DisplayVersion, Publisher, InstallDate, UninstallString |
        Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
}
Save-Export 'scheduled-tasks.csv' {
    param($path)
    Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' } | Select-Object TaskPath, TaskName, State |
        Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
}
Save-Export 'powercfg-list.txt' {
    param($path)
    powercfg /list | Set-Content -LiteralPath $path -Encoding UTF8
    if ($LASTEXITCODE) { throw 'Cannot read plans' }
}
$active = $null
if (!$Required.Count -or $Required -like 'powerplan-*') {
    $active = [regex]::Match((powercfg /getactivescheme | Out-String), '([0-9a-fA-F-]{36})').Value
    if (!$active -or $LASTEXITCODE) { throw 'Cannot read active plan' }
    Save-Export "powerplan-$active.pow" {
        param($path)
        & powercfg /export $path $active 2>$null | Out-Null
        if ($LASTEXITCODE) { throw 'Cannot export plan' }
    }
}
[ordered]@{ time = (Get-Date).ToString('o'); reason = $Reason; files = $done.ToArray(); absent = $absent; failed = $failed; activePowerPlan = $active } |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'manifest.json') -Encoding UTF8
if ($failed.Count -or @($Required | Where-Object { $_ -notin $done -and $_ -notin $absent }).Count) {
    throw "Incomplete backup. Review $dir\manifest.json before proceeding."
}
[void](Write-WMJournal @{ kind = 'backup'; path = $dir; reason = $Reason; undoable = $false })
Write-Output "Backed up $($done.Count) items."
Write-Output "BACKUP_DIR: $dir"
