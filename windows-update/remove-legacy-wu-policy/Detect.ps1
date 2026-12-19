<#
.SYNOPSIS
    Intune Remediation - DETECTION
    Detects leftover legacy Windows Update policy values (GPO-style registry) that
    disable or restrict automatic updates and conflict with WUfB / Autopatch.

    This environment is Entra-only (no AD/GPO/WSUS), so any of these values are leftovers
    from a previous MSP, RMM tool, vendor image, or local policy.

    Exit 0 = compliant, Exit 1 = issue found (remediation runs)
    Run as SYSTEM, 64-bit PowerShell = Yes
#>

$WUKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$AUKey = "$WUKey\AU"

$Issues = @()

# --- AU subkey ---
if (Test-Path $AUKey) {
    $au = Get-ItemProperty -Path $AUKey -ErrorAction SilentlyContinue

    if ($null -ne $au.NoAutoUpdate -and $au.NoAutoUpdate -eq 1) {
        $Issues += "NoAutoUpdate=1"
    }
    if ($null -ne $au.AUOptions) {
        $Issues += "AUOptions=$($au.AUOptions)"
    }
    if ($null -ne $au.UseWUServer -and $au.UseWUServer -eq 1) {
        $Issues += "UseWUServer=1"
    }
}

# --- Parent WindowsUpdate key ---
if (Test-Path $WUKey) {
    $wu = Get-ItemProperty -Path $WUKey -ErrorAction SilentlyContinue

    if ($wu.WUServer) {
        $Issues += "WUServer=$($wu.WUServer)"
    }
    if ($wu.WUStatusServer) {
        $Issues += "WUStatusServer=$($wu.WUStatusServer)"
    }
    if ($null -ne $wu.DisableWindowsUpdateAccess -and $wu.DisableWindowsUpdateAccess -eq 1) {
        $Issues += "DisableWindowsUpdateAccess=1"
    }
}

if ($Issues.Count -gt 0) {
    Write-Output "Legacy WU policy found: $($Issues -join '; ')"
    exit 1
}

Write-Output "Compliant: no legacy WU policy values"
exit 0
