[CmdletBinding()]
param([ValidateSet('General','Gaming','Streaming','Developer','Laptop')][string]$Profile = 'General')
$ErrorActionPreference = 'Stop'
$message = 'The monthly check could not finish. Run a manual audit to review the error.'
try {
    $output = & (Join-Path $PSScriptRoot 'Invoke-Audit.ps1') -Mode Audit -Profile $Profile -Label monthly -Quiet
    $path = ($output | Where-Object { $_ -like 'AUDIT_JSON: *' }) -replace '^AUDIT_JSON: ',''
    $report = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $issues = @($report.findings | Where-Object severity -in 'high','medium').Count
    $message = $null
    if ($issues -or $report.incomplete.Count) {
        $message = "$issues high or medium findings. $(@($report.incomplete | Sort-Object -Unique).Count) incomplete sections. Review the latest HTML dashboard in %LOCALAPPDATA%\WindowsMaintenance\reports."
    }
} finally {
    if ($message) { [void](New-Object -ComObject WScript.Shell).Popup($message, 60, 'Windows maintenance', 48) }
}
