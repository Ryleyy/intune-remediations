# Remediate_KioskAutoLogon.ps1 (v1.2)
# Intune Remediation - remediation script (run as SYSTEM, 64-bit).
#
# Fixes kiosk auto-logon (kioskUser0, set up by Assigned Access). Kiosks only - it does
# nothing on a PC without an Assigned Access config. It:
#   1. Removes ALL leftover DeviceLock policy values (password required, min length, etc.)
#   2. Removes leftover EAS password policy values (these reset AutoAdminLogon at every boot)
#   3. Removes leftover PreferredAadTenantDomainName (makes auto-logon try kioskUser0@domain),
#      both the PolicyManager copy and Policies\Microsoft\AzureADAccount\PreferredTenantDomainName
#      (the copy the Entra sign-in actually reads; it survives the policy being removed)
#   4. If auto-logon is still off, re-applies the SAME kiosk XML that Intune delivered, so
#      Assigned Access rebuilds kioskUser0 and its auto-logon credential from scratch
#      (setting AutoAdminLogon by hand doesn't work - the stored credential is gone).
#   5. Clears kioskUser0's "must change password at next logon" flag and sets its password to
#      never expire (run before AND after a rebuild, since a rebuilt account can come back flagged).
#      Only flags change - the stored auto-logon password is untouched.
#      If Windows still refuses with error 1938 (EAS values held in memory until restart),
#      exits 1 so Intune retries after the next reboot.
#
# v1.1 - added step 5 (kioskUser0 password flags).
# v1.2 - DeviceLock cleanup limited to PASSWORD settings (stops an hourly fight with the OIB
#        lock-screen policy, which also writes DeviceLock values).
#        If the must-change flag can't be cleared even though no EAS values are left (the flag is
#        stuck on the account), deletes kioskUser0 + its profile and rebuilds it from the kiosk XML.
#        Also rebuilds when kioskUser0 is missing. Never deletes the account while it's signed in,
#        and only after the kiosk XML has been read from the MDM bridge (must run as SYSTEM).
# Every change is logged. Does not reboot; the kiosk signs in at the next restart.
#
# Exit 0 = fixed, exit 1 = failed (Intune retries on the next schedule).

$ErrorActionPreference = 'Stop'
$aaKey    = 'HKLM:\SOFTWARE\Microsoft\Windows\AssignedAccessConfiguration'
$winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$pmRoot   = 'HKLM:\SOFTWARE\Microsoft\PolicyManager'
$easKey   = 'HKLM:\SYSTEM\CurrentControlSet\Control\EAS\Policies'
$backup   = 'C:\ProgramData\IntuneRemediations\Kiosk\AssignedAccess-backup.xml'

# Writes straight to stdout (Intune captures it) without polluting function return values.
function Write-Log([string]$Message) { [Console]::Out.WriteLine($Message) }

function Get-EasValues {
    if (Test-Path $easKey) { @((Get-Item $easKey).Property) } else { @() }
}

# Returns $true if the account is fine (or absent), $false if it must be deleted and rebuilt.
function Repair-KioskAccount {
    $u = Get-LocalUser -Name 'kioskUser0' -ErrorAction SilentlyContinue
    if (-not $u) { Write-Log 'kioskUser0 not present - skipping password flags.'; return $true }

    if (-not $u.PasswordLastSet) {
        # PS 5.1: with ErrorAction Stop, redirected native stderr would throw before we can read the exit code
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $out = & net.exe user kioskUser0 /logonpasswordchg:no 2>&1
        $netExit = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($netExit -ne 0) {
            $eas = Get-EasValues
            if ($eas.Count -gt 0) {
                throw "Could not clear must-change flag (net user exit $netExit) and EAS values are still present ($($eas -join ',')) - will retry next run."
            }
            Write-Log "Must-change flag is stuck on kioskUser0 (net user: $($out -join ' ')) with no EAS values left - account will be recreated."
            return $false
        }
        Write-Log 'Cleared kioskUser0 "must change password at next logon".'
        $u = Get-LocalUser -Name 'kioskUser0'   # re-read: clearing the flag starts the expiry clock
    }
    if ($u.PasswordExpires) {
        Set-LocalUser -Name 'kioskUser0' -PasswordNeverExpires $true
        Write-Log "Set kioskUser0 password to never expire (was expiring $($u.PasswordExpires))."
    }

    $u = Get-LocalUser -Name 'kioskUser0'
    Write-Log "kioskUser0: PasswordLastSet=$($u.PasswordLastSet) PasswordExpires=$($u.PasswordExpires)"
    return [bool]$u.PasswordLastSet
}

function Remove-KioskAccount {
    $u = Get-LocalUser -Name 'kioskUser0' -ErrorAction SilentlyContinue
    if (-not $u) { return }
    $sid  = $u.SID.Value
    $prof = Get-CimInstance Win32_UserProfile -Filter "SID='$sid'" -ErrorAction SilentlyContinue
    if ($prof -and $prof.Loaded) { throw 'kioskUser0 is signed in - not deleting it; will retry next run.' }
    Remove-LocalUser -Name 'kioskUser0'
    Write-Log "Deleted local account kioskUser0 ($sid)."
    if ($prof) {
        Remove-CimInstance -InputObject $prof
        Write-Log "Deleted kioskUser0 profile ($($prof.LocalPath))."
    }
}

try {
    if (-not (Test-Path $aaKey)) { Write-Output 'SKIP: Assigned Access not configured.'; exit 0 }

    # --- 1 + 3. PolicyManager leftovers (current + every MDM provider copy) ---
    $areas = @{ 'DeviceLock' = '^(DevicePasswordEnabled|AllowSimpleDevicePassword|AlphanumericDevicePasswordRequired|MinDevicePasswordLength|MinDevicePasswordComplexCharacters|DevicePasswordExpiration|DevicePasswordHistory|MaxDevicePasswordFailedAttempts|MaxInactivityTimeDeviceLock|MinimumPasswordAge)'; 'Authentication' = '^PreferredAadTenantDomainName' }
    foreach ($area in $areas.Keys) {
        $keys = @(Join-Path $pmRoot "current\device\$area")
        $keys += Get-ChildItem (Join-Path $pmRoot 'providers') -ErrorAction SilentlyContinue |
                 ForEach-Object { Join-Path $_.PSPath "default\Device\$area" }
        foreach ($k in $keys) {
            if (-not (Test-Path $k)) { continue }
            foreach ($p in ((Get-Item $k).Property | Where-Object { $_ -match $areas[$area] })) {
                $old = (Get-ItemProperty $k -Name $p -ErrorAction SilentlyContinue).$p
                Remove-ItemProperty -Path $k -Name $p
                Write-Output "Removed $area\$p (was '$old') from $($k -replace '.*PolicyManager','PolicyManager')"
            }
        }
    }

    # --- 3b. Tenant domain copy the Entra sign-in actually reads (survives policy removal) ---
    $aadKey = 'HKLM:\SOFTWARE\Policies\Microsoft\AzureADAccount'
    $aadVal = (Get-ItemProperty $aadKey -ErrorAction SilentlyContinue).PreferredTenantDomainName
    if ($aadVal) {
        Remove-ItemProperty -Path $aadKey -Name 'PreferredTenantDomainName'
        Write-Output "Removed AzureADAccount\PreferredTenantDomainName (was '$aadVal')"
    }

    # --- 2. EAS password policy leftovers ---
    if (Test-Path $easKey) {
        foreach ($p in (Get-Item $easKey).Property) {
            $old = (Get-ItemProperty $easKey -Name $p -ErrorAction SilentlyContinue).$p
            Remove-ItemProperty -Path $easKey -Name $p
            Write-Output "Removed EAS policy value '$p' (was '$old')"
        }
    }

    # --- 5a. kioskUser0 password flags (before any rebuild) ---
    $accountOk = Repair-KioskAccount
    $accountMissing = -not (Get-LocalUser -Name 'kioskUser0' -ErrorAction SilentlyContinue)

    # --- 4. Rebuild auto-logon if it's still off ---
    $wl = Get-ItemProperty $winlogon
    $autoLogonOk = ("$($wl.AutoAdminLogon)" -eq '1' -and $wl.DefaultUserName -eq 'kioskUser0')
    if ($autoLogonOk -and $accountOk -and -not $accountMissing) {
        Write-Output 'Auto-logon already set for kioskUser0 - no rebuild needed.'
    }
    else {
        Write-Output "Rebuilding kiosk account (AutoAdminLogon=$($wl.AutoAdminLogon), DefaultUserName=$($wl.DefaultUserName), accountOk=$accountOk, accountMissing=$accountMissing) - re-applying kiosk config."
        # Read the kiosk XML BEFORE touching the account - only SYSTEM can read the MDM bridge.
        $me = [Security.Principal.WindowsIdentity]::GetCurrent()
        if (-not $me.IsSystem) { throw "Must run as SYSTEM (running as $($me.Name)) - the MDM bridge is SYSTEM-only. Nothing changed." }
        $ns = 'root\cimv2\mdm\dmmap'; $class = 'MDM_AssignedAccess'
        $aa = Get-CimInstance -Namespace $ns -ClassName $class
        if (-not $aa.Configuration) { throw 'No kiosk config in the MDM bridge - wait for the next Intune sync. Nothing changed.' }
        $xml = [System.Net.WebUtility]::HtmlDecode($aa.Configuration)
        if ($xml -notmatch '<AutoLogonAccount') { throw 'Kiosk config has no AutoLogonAccount - not rebuilding. Nothing changed.' }

        if (-not $accountOk) { Remove-KioskAccount }

        New-Item -Path (Split-Path $backup) -ItemType Directory -Force | Out-Null
        Set-Content -Path $backup -Value $xml -Encoding UTF8

        $aa.Configuration = $null
        Set-CimInstance -CimInstance $aa
        Start-Sleep -Seconds 15

        $aa = Get-CimInstance -Namespace $ns -ClassName $class
        $aa.Configuration = [System.Net.WebUtility]::HtmlEncode($xml)
        Set-CimInstance -CimInstance $aa
        Start-Sleep -Seconds 20

        $wl = Get-ItemProperty $winlogon
        $u  = Get-LocalUser -Name 'kioskUser0' -ErrorAction SilentlyContinue
        Write-Output "Rebuilt: kioskUser0 exists=$([bool]$u) | AutoAdminLogon=$($wl.AutoAdminLogon) DefaultUserName=$($wl.DefaultUserName)"
        if ("$($wl.AutoAdminLogon)" -ne '1') { throw 'AutoAdminLogon still not 1 after rebuild - check for a policy still applying.' }

        # --- 5b. Rebuilt account can come back flagged ---
        if (-not (Get-LocalUser -Name 'kioskUser0' -ErrorAction SilentlyContinue)) { throw 'kioskUser0 was not recreated by Assigned Access.' }
        if (-not (Repair-KioskAccount)) { throw 'Rebuilt kioskUser0 is still flagged must-change - needs a look.' }
    }

    Write-Output 'FIXED. Kiosk auto-logon takes effect at next restart.'
    exit 0
}
catch {
    Write-Output "ERROR: $($_.Exception.Message)"
    exit 1
}
