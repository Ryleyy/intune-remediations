# Detect_KioskAutoLogon.ps1 (v1.2)
# Intune Remediation - detection script (run as SYSTEM, 64-bit).
# Exit 0 = compliant / not a kiosk, exit 1 = run remediation.
#
# Kiosk auto-logon (kioskUser0, set up by Assigned Access) breaks if any of these are on the PC:
#   - DeviceLock password policy values      (Windows turns AutoAdminLogon off)
#   - EAS password policy values             (Windows turns AutoAdminLogon off at every boot)
#   - PreferredAadTenantDomainName           (Windows signs in "kioskUser0@<domain>" -> no such user)
#     Two copies: PolicyManager, AND Policies\Microsoft\AzureADAccount\PreferredTenantDomainName
#     (the copy the Entra sign-in actually reads - it survives the policy being removed)
#   - kioskUser0 flagged "must change password at next logon", or its password set to expire
#     (the account gets flagged if it was created while EAS/DeviceLock values were present;
#      auto-logon then stops at a change-password prompt)
# Kiosks are excluded from the policies that set these, but the values stay behind on the PC.
#
# v1.1 - added the kioskUser0 password-flag check.
# v1.2 - DeviceLock check limited to PASSWORD settings (non-password DeviceLock values such as
#        PreventEnablingLockScreenCamera come from the OIB lock-screen policy and are harmless);
#        flags a missing kioskUser0 when auto-logon points at it, so the account gets rebuilt.

$aaKey    = 'HKLM:\SOFTWARE\Microsoft\Windows\AssignedAccessConfiguration'
$winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$pmRoot   = 'HKLM:\SOFTWARE\Microsoft\PolicyManager'
$easKey   = 'HKLM:\SYSTEM\CurrentControlSet\Control\EAS\Policies'

if (-not (Test-Path $aaKey)) { Write-Output 'N/A: Assigned Access not configured.'; exit 0 }

$problems = @()

# PolicyManager keys: current + each MDM provider copy
$areas = @{ 'DeviceLock' = '^(DevicePasswordEnabled|AllowSimpleDevicePassword|AlphanumericDevicePasswordRequired|MinDevicePasswordLength|MinDevicePasswordComplexCharacters|DevicePasswordExpiration|DevicePasswordHistory|MaxDevicePasswordFailedAttempts|MaxInactivityTimeDeviceLock|MinimumPasswordAge)'; 'Authentication' = '^PreferredAadTenantDomainName' }
foreach ($area in $areas.Keys) {
    $keys = @(Join-Path $pmRoot "current\device\$area")
    $keys += Get-ChildItem (Join-Path $pmRoot 'providers') -ErrorAction SilentlyContinue |
             ForEach-Object { Join-Path $_.PSPath "default\Device\$area" }
    foreach ($k in $keys) {
        if (-not (Test-Path $k)) { continue }
        $hit = (Get-Item $k).Property | Where-Object { $_ -match $areas[$area] }
        if ($hit) { $problems += "$area values present ($($hit -join ','))" }
    }
}

$aadKey = 'HKLM:\SOFTWARE\Policies\Microsoft\AzureADAccount'
$aadVal = (Get-ItemProperty $aadKey -ErrorAction SilentlyContinue).PreferredTenantDomainName
if ($aadVal) { $problems += "AzureADAccount PreferredTenantDomainName present ($aadVal)" }

if ((Test-Path $easKey) -and (Get-Item $easKey).Property) {
    $problems += "EAS password values present ($((Get-Item $easKey).Property -join ','))"
}

$wl = Get-ItemProperty $winlogon -ErrorAction SilentlyContinue
if ("$($wl.AutoAdminLogon)" -ne '1' -or $wl.DefaultUserName -ne 'kioskUser0') {
    $problems += "Auto-logon not set (AutoAdminLogon=$($wl.AutoAdminLogon), DefaultUserName=$($wl.DefaultUserName))"
}

$ku = Get-LocalUser -Name 'kioskUser0' -ErrorAction SilentlyContinue
if ($ku) {
    if (-not $ku.PasswordLastSet) { $problems += 'kioskUser0 must change password at next logon' }
    if ($ku.PasswordExpires)      { $problems += "kioskUser0 password expires ($($ku.PasswordExpires))" }
}
elseif ($wl.DefaultUserName -eq 'kioskUser0') {
    $problems += 'kioskUser0 missing (auto-logon points at it) - needs rebuild'
}

if ($problems) {
    Write-Output ('NEEDS FIX: ' + (($problems | Select-Object -Unique) -join ' | '))
    exit 1
}
Write-Output 'OK: kiosk auto-logon configured, kioskUser0 password flags clean, no blocking policy leftovers.'
exit 0
