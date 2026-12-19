# Remediation - Weekly Restart (Saturdays 2:00 AM local time)
# Missed runs (asleep/off at 2am) fire on next wake/boot. Restart is skipped if
# the PC booted within the last 12 hours (a fresh boot already did the job).
$TaskName = 'WeeklyRestart'
$Version  = '2'   # keep in sync with detection
$Dir      = "$env:ProgramData\IntuneRemediations"
$Script   = "$Dir\WeeklyRestart.ps1"

try {
    New-Item -Path $Dir -ItemType Directory -Force | Out-Null

    @'
$uptime = (Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
if ($uptime.TotalHours -lt 12) { exit 0 }
& "$env:SystemRoot\System32\shutdown.exe" /r /f /t 300 /d p:0:0 /c "IT scheduled weekly restart. Save your work - this PC will restart in 5 minutes."
'@ | Set-Content -Path $Script -Encoding UTF8 -Force

    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`""

    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Saturday -At '2:00AM'

    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

    # StartWhenAvailable ON: missed run (asleep/off) executes on next wake/boot.
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

    Register-ScheduledTask -TaskName $TaskName -TaskPath '\' -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings `
        -Description "Weekly restart Saturday 2:00 AM - managed by Intune Remediation v$Version" `
        -Force | Out-Null

    Write-Output "Registered $TaskName v$Version"
    exit 0
}
catch {
    Write-Output "Failed: $($_.Exception.Message)"
    exit 1
}
