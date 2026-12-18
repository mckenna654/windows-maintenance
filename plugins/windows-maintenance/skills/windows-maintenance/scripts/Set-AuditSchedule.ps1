# Manage the current user's monthly inspection. Preview by default.
[CmdletBinding()]
param(
    [ValidateSet('Enable','Disable','Status')][string]$Action = 'Status',
    [ValidateSet('General','Gaming','Streaming','Developer','Laptop')][string]$Profile = 'General',
    [ValidateRange(0,23)][int]$Hour = 18,
    [switch]$Execute
)
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$name = "WindowsMaintenance-Audit-$($identity.User.Value)"
$service = New-Object -ComObject 'Schedule.Service'
$service.Connect()
$folder = $service.GetFolder('\')
$existing = @($folder.GetTasks(1) | Where-Object Name -eq $name)
$owner = 'WindowsMaintenance monthly read-only audit'
if ($existing.Count -and $existing[0].Definition.RegistrationInfo.Description -ne $owner) { throw 'Task name in use by another application' }
if ($Action -eq 'Status') {
    if ($existing.Count) { Write-Output "AUDIT_SCHEDULE: enabled. Next run $($existing[0].NextRunTime)" }
    else { Write-Output 'AUDIT_SCHEDULE: disabled' }
    return
}
if ($Action -eq 'Disable') {
    if (!$Execute) { Write-Output "Would unregister $name. Retains reports and audit files."; return }
    if ($existing.Count) { $folder.DeleteTask($name, 0) }
    Write-Output 'AUDIT_SCHEDULE: disabled'
    return
}

$task = $service.NewTask(0)
$task.RegistrationInfo.Description = $owner
$task.Principal.UserId = $identity.Name
$task.Principal.LogonType = 3 # interactive user
$task.Principal.RunLevel = 0
$task.Settings.StartWhenAvailable = $true
$task.Settings.ExecutionTimeLimit = 'PT15M'
$task.Settings.MultipleInstances = 2
$trigger = $task.Triggers.Create(4) # monthly
$trigger.StartBoundary = (Get-Date).Date.AddHours($Hour).ToString('yyyy-MM-ddTHH:mm:ss')
$trigger.DaysOfMonth = 1
$trigger.MonthsOfYear = 4095
$program = $task.Actions.Create(0)
$program.Path = (Get-Process -Id $PID).Path
# Retain a versioned snapshot so plugin cache eviction cannot break the task.
$base = Join-Path $env:LOCALAPPDATA 'WindowsMaintenance\scheduled'
$dest = Join-Path $base ([guid]::NewGuid().ToString('N'))
$runner = Join-Path $dest 'scripts\Invoke-MonthlyAudit.ps1'
$program.Arguments = "-NoProfile -NonInteractive -File ""$runner"" -Profile $Profile"
if (!$Execute) {
    Write-Output ("Would schedule a read-only {0} audit on day 1 each month at {1:00}:00 local time for the signed-in user. No cleanup." -f $Profile,$Hour)
    return
}
foreach ($subdir in 'scripts','config') {
    $null = New-Item -ItemType Directory -Path (Join-Path $dest $subdir) -Force
}
foreach ($file in 'Invoke-MonthlyAudit','Invoke-Audit','WinMaint.Common','WinMaint.Diagnostics','WinMaint.Dashboard') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "$file.ps1") -Destination (Join-Path $dest 'scripts')
}
Copy-Item -Path (Join-Path $PSScriptRoot '..\config\*.json') -Destination (Join-Path $dest 'config')
$registered = $folder.RegisterTaskDefinition($name, $task, 6, $identity.Name, $null, 3)
Write-Output "AUDIT_SCHEDULE: enabled. Next run $($registered.NextRunTime)"
