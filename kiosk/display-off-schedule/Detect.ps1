# Win - Displays - REM - Display-Off Schedule - v1.0 - DETECTION
# Compliant when the helper script (v1.0) and the \Remediations\DisplayOffSchedule task (v1.0) are both present.

$Version    = 'v1.0'
$HelperPath = 'C:\ProgramData\IntuneRemediations\DisplaySchedule\DisplaySchedule.ps1'
$TaskPath   = '\Remediations\'
$TaskName   = 'DisplayOffSchedule'

try {
    if (-not (Test-Path $HelperPath)) {
        Write-Output "Non-compliant: helper script missing"
        exit 1
    }
    $firstLine = Get-Content -Path $HelperPath -TotalCount 1
    if ($firstLine -notmatch [regex]::Escape($Version)) {
        Write-Output "Non-compliant: helper script is not $Version"
        exit 1
    }

    $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-Output "Non-compliant: scheduled task missing"
        exit 1
    }
    if ($task.Description -ne $Version) {
        Write-Output "Non-compliant: scheduled task is '$($task.Description)', expected $Version"
        exit 1
    }
    if ($task.State -eq 'Disabled') {
        Write-Output "Non-compliant: scheduled task is disabled"
        exit 1
    }

    # Report the last helper log line for visibility in Intune
    $log = 'C:\ProgramData\IntuneRemediations\DisplaySchedule\DisplaySchedule.log'
    $last = if (Test-Path $log) { Get-Content $log -Tail 1 } else { 'no log yet' }
    Write-Output "Compliant: display schedule $Version present. Last: $last"
    exit 0
}
catch {
    Write-Output "Non-compliant: detection error - $($_.Exception.Message)"
    exit 1
}
