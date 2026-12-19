# Detection - Weekly Restart
# Exit 0 = task + script present and current; Exit 1 = run remediation
$TaskName = 'WeeklyRestart'
$Version  = '2'   # bump here AND in remediation to push changes
$Script   = "$env:ProgramData\IntuneRemediations\WeeklyRestart.ps1"

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task -and $task.Description -like "*v$Version" -and (Test-Path $Script)) {
    Write-Output "Compliant: $TaskName v$Version present"
    exit 0
}
Write-Output "Non-compliant: $TaskName missing, script missing, or not v$Version"
exit 1
