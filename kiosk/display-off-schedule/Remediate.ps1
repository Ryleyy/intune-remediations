# Win - Displays - REM - Display-Off Schedule - v1.0 - REMEDIATION
# Writes a helper script and registers a SYSTEM scheduled task that runs it at startup and every 5 minutes.
# The helper turns the display off overnight (PC stays awake for updates and the nightly restart):
#   Sep, Oct, Nov : display off 9:00 PM - 5:00 AM
#   All other months: display off 6:00 PM - 6:00 AM
# Method: at night the AC "Turn off display after" timeout is set to 1 minute (nobody touches the
# display, so it blanks a minute later and stays off - this also survives the 2 AM restart).
# In the morning the timeout goes back to Never and the display is forced back on.
# AC sleep is also forced to Never so the PC never sleeps.

$Version    = 'v1.0'
$Folder     = 'C:\ProgramData\IntuneRemediations\DisplaySchedule'
$HelperPath = Join-Path $Folder 'DisplaySchedule.ps1'
$TaskPath   = '\Remediations\'
$TaskName   = 'DisplayOffSchedule'

$Helper = @'
# Display-off schedule - v1.0
$ErrorActionPreference = 'Stop'

$Folder = 'C:\ProgramData\IntuneRemediations\DisplaySchedule'
$Log    = Join-Path $Folder 'DisplaySchedule.log'
function Write-Log([string]$Message) {
    if ((Test-Path $Log) -and ((Get-Item $Log).Length -gt 1MB)) { Remove-Item $Log -Force }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" | Add-Content -Path $Log
}

# ---- Schedule -------------------------------------------------------------
$Now = Get-Date
if ($Now.Month -in 9, 10, 11) { $OffHour = 21; $OnHour = 5 }   # Sep-Nov: 9 PM - 5 AM
else                          { $OffHour = 18; $OnHour = 6 }   # rest of year: 6 PM - 6 AM
$IsNight = ($Now.Hour -ge $OffHour) -or ($Now.Hour -lt $OnHour)

# ---- Power setting GUIDs --------------------------------------------------
$SUB_VIDEO   = '7516b95f-f776-4464-8c53-06167f40cc99'
$VIDEOIDLE   = '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e'   # Turn off display after (seconds)
$SUB_SLEEP   = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
$STANDBYIDLE = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'   # Sleep after (seconds)

function Get-ACIndex([string]$Sub, [string]$Setting) {
    $line = powercfg /q SCHEME_CURRENT $Sub $Setting | Select-String 'Current AC Power Setting Index'
    if (-not $line) { return $null }
    return [Convert]::ToInt32(($line.ToString() -split ':')[-1].Trim(), 16)
}

function Set-ACIndex([string]$Sub, [string]$Setting, [int]$Value) {
    powercfg /setacvalueindex SCHEME_CURRENT $Sub $Setting $Value | Out-Null
    powercfg /setactive SCHEME_CURRENT | Out-Null
}

try {
    # Warn if a policy is pinning the display timeout (policy overrides powercfg)
    $polKey = "HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\$VIDEOIDLE"
    if ((Test-Path $polKey) -and ($null -ne (Get-ItemProperty $polKey -ErrorAction SilentlyContinue).ACSettingIndex)) {
        Write-Log "WARNING: display timeout is set by policy ($polKey) - powercfg changes will not take effect"
    }

    # PC must never sleep on AC (updates + nightly restart need it awake)
    if ((Get-ACIndex $SUB_SLEEP $STANDBYIDLE) -ne 0) {
        Set-ACIndex $SUB_SLEEP $STANDBYIDLE 0
        Write-Log "Set AC sleep to Never"
    }

    $Current = Get-ACIndex $SUB_VIDEO $VIDEOIDLE
    $Target  = if ($IsNight) { 60 } else { 0 }

    if ($Current -ne $Target) {
        Set-ACIndex $SUB_VIDEO $VIDEOIDLE $Target
        if ($IsNight) {
            Write-Log "Night window ($OffHour`:00-$OnHour`:00): display timeout set to 1 minute"
        }
        else {
            # Force the display back on: ES_CONTINUOUS | ES_DISPLAY_REQUIRED, hold briefly, then release
            Add-Type -Namespace Rem -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);'
            [Rem.Power]::SetThreadExecutionState([uint32]'0x80000002') | Out-Null
            Start-Sleep -Seconds 10
            [Rem.Power]::SetThreadExecutionState([uint32]'0x80000000') | Out-Null
            Write-Log "Day window: display timeout set to Never and display woken"
        }
    }
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 1
}
exit 0
'@

try {
    if (-not (Test-Path $Folder)) { New-Item -Path $Folder -ItemType Directory -Force | Out-Null }
    Set-Content -Path $HelperPath -Value $Helper -Encoding UTF8 -Force

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$HelperPath`""

    $triggers = @(
        New-ScheduledTaskTrigger -AtStartup
        New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 5)
    )

    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                    -StartWhenAvailable -MultipleInstances IgnoreNew `
                    -ExecutionTimeLimit (New-TimeSpan -Minutes 2)

    Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Description $Version `
        -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Force | Out-Null

    # Apply immediately
    Start-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName

    Write-Output "Remediated: display schedule $Version installed and started"
    exit 0
}
catch {
    Write-Output "Remediation failed: $($_.Exception.Message)"
    exit 1
}
