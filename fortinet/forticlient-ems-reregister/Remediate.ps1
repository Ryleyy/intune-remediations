# Win - REM - FortiClient - D - Re-register EMS Invite - v1.0
# REMEDIATION script (run as SYSTEM, 64-bit PowerShell)
# Unregisters the stuck client from the Domain-verified invite and re-registers
# it with the no-verification (None) invitation code.

$InviteCode = '<YOUR-EMS-INVITATION-CODE>'   # no-verification invite from FortiClient EMS

$esnac  = 'C:\Program Files\Fortinet\FortiClient\FortiESNAC.exe'
$logOut = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs\FortiClient_ReRegister.log"

function Write-Log($msg) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg"
    Add-Content -Path $logOut -Value $line
    Write-Output $line
}

if ($InviteCode -like '<*>') { Write-Output 'Not configured: set $InviteCode first.'; exit 1 }
if (-not (Test-Path $esnac)) { Write-Log 'FortiESNAC.exe not found'; exit 1 }

Write-Log '--- Re-register start ---'
Write-Log ("Before: " + ((& $esnac -d 2>&1) -join ' | '))

# Clear the stuck Domain-invite registration
$u = (& $esnac -u 2>&1) -join ' | '
Write-Log "Unregister: $u"
Start-Sleep -Seconds 10

# Register with the None invitation
$r = (& $esnac -r $InviteCode 2>&1) -join ' | '
Write-Log "Register: $r"
Start-Sleep -Seconds 20

Write-Log ("After: " + ((& $esnac -d 2>&1) -join ' | '))
Write-Log '--- Re-register end ---'
exit 0