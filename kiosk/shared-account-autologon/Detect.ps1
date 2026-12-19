# Detect-SharedAutoLogon.ps1  (v1.0)
# Intune Remediation - DETECTION. Run as SYSTEM, 64-bit PowerShell.
# Exit 0 = compliant (or not applicable), exit 1 = run remediation.
#
# Checks that a shared PC auto-logs in as the local shared account and locks after logon:
#   - local shared account exists, password never expires, no "must change password" flag
#   - Winlogon: AutoAdminLogon=1, DefaultUserName/DefaultDomainName = shared account / computer name,
#     no plaintext DefaultPassword, no AutoLogonCount
#   - LSA DefaultPassword secret holds the expected password
#   - no DeviceLock / EAS password values, no preferred tenant domain (these turn auto-login off)
#   - DevicePasswordLessBuildVersion is not 2
#   - "Lock After Auto-Logon" scheduled task exists

$AutoLogonUser = 'shareduser'
$Password  = '<SET-A-PASSWORD>'   # placeholder - see README before deploying
$TaskName  = 'Lock After Auto-Logon'

if ($Password -eq '<SET-A-PASSWORD>') { Write-Output 'Not configured: set $AutoLogonUser and $Password first.'; exit 0 }

$pmRoot   = 'HKLM:\SOFTWARE\Microsoft\PolicyManager'
$easKey   = 'HKLM:\SYSTEM\CurrentControlSet\Control\EAS\Policies'
$winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AutoLogonLsa {
    [StructLayout(LayoutKind.Sequential)] struct LSA_UNICODE_STRING { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
    [StructLayout(LayoutKind.Sequential)] struct LSA_OBJECT_ATTRIBUTES { public int Length; public IntPtr RootDirectory; public IntPtr ObjectName; public uint Attributes; public IntPtr SecurityDescriptor; public IntPtr SecurityQualityOfService; }
    [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, uint DesiredAccess, out IntPtr PolicyHandle);
    [DllImport("advapi32.dll")] static extern uint LsaRetrievePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, out IntPtr PrivateData);
    [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr h);
    [DllImport("advapi32.dll")] static extern uint LsaFreeMemory(IntPtr b);
    public static string Get(string key) {
        var attr = new LSA_OBJECT_ATTRIBUTES(); attr.Length = Marshal.SizeOf(attr);
        IntPtr h; uint st = LsaOpenPolicy(IntPtr.Zero, ref attr, 0x00000004, out h);
        if (st != 0) throw new Exception("LsaOpenPolicy failed: 0x" + st.ToString("X"));
        var k = new LSA_UNICODE_STRING(); k.Buffer = Marshal.StringToHGlobalUni(key);
        k.Length = (ushort)(key.Length * 2); k.MaximumLength = (ushort)(key.Length * 2 + 2);
        IntPtr data; st = LsaRetrievePrivateData(h, ref k, out data);
        Marshal.FreeHGlobal(k.Buffer); LsaClose(h);
        if (st == 0xC0000034) return null;
        if (st != 0) throw new Exception("LsaRetrievePrivateData failed: 0x" + st.ToString("X"));
        var s = (LSA_UNICODE_STRING)Marshal.PtrToStructure(data, typeof(LSA_UNICODE_STRING));
        string val = Marshal.PtrToStringUni(s.Buffer, s.Length / 2);
        LsaFreeMemory(data);
        return val;
    }
}
'@

$u = Get-LocalUser -Name $AutoLogonUser -ErrorAction SilentlyContinue
if (-not $u) { Write-Output "N/A: local user '$AutoLogonUser' not found."; exit 0 }

$problems = @()

# Account flags
if (-not $u.PasswordLastSet) { $problems += "$AutoLogonUser must change password at next logon" }
if ($u.PasswordExpires)      { $problems += "$AutoLogonUser password expires ($($u.PasswordExpires))" }
if (-not $u.Enabled)         { $problems += "$AutoLogonUser is disabled" }

# Winlogon
$wl = Get-ItemProperty $winlogon
if ("$($wl.AutoAdminLogon)" -ne '1')              { $problems += "AutoAdminLogon=$($wl.AutoAdminLogon)" }
if ($wl.DefaultUserName -ne $AutoLogonUser)           { $problems += "DefaultUserName=$($wl.DefaultUserName)" }
if ($wl.DefaultDomainName -ne $env:COMPUTERNAME)  { $problems += "DefaultDomainName=$($wl.DefaultDomainName)" }
if ($null -ne $wl.DefaultPassword)                { $problems += 'Plaintext DefaultPassword present' }
if ($null -ne $wl.AutoLogonCount)                 { $problems += "AutoLogonCount=$($wl.AutoLogonCount)" }

# LSA secret
try {
    $secret = [AutoLogonLsa]::Get('DefaultPassword')
    if ($null -eq $secret)      { $problems += 'LSA DefaultPassword not set' }
    elseif ($secret -cne $Password) { $problems += 'LSA DefaultPassword does not match' }
} catch { $problems += "LSA read error: $($_.Exception.Message)" }

# DeviceLock / tenant domain leftovers in PolicyManager
$areas = @{
    'DeviceLock'     = '^(DevicePasswordEnabled|AllowSimpleDevicePassword|AlphanumericDevicePasswordRequired|MinDevicePasswordLength|MinDevicePasswordComplexCharacters|DevicePasswordExpiration|DevicePasswordHistory|MaxDevicePasswordFailedAttempts|MaxInactivityTimeDeviceLock|MinimumPasswordAge)'
    'Authentication' = '^PreferredAadTenantDomainName'
}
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

# EAS values
if ((Test-Path $easKey) -and (Get-Item $easKey).Property) {
    $problems += "EAS values present ($((Get-Item $easKey).Property -join ','))"
}

# Preferred tenant domain policy
$aad = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\AzureADAccount' -ErrorAction SilentlyContinue).PreferredTenantDomainName
if ($aad) { $problems += "PreferredTenantDomainName=$aad" }

# Passwordless toggle
$pl = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device' -ErrorAction SilentlyContinue).DevicePasswordLessBuildVersion
if ($pl -eq 2) { $problems += 'DevicePasswordLessBuildVersion=2' }

# Lock task
if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) { $problems += "Task '$TaskName' missing" }

if ($problems) { Write-Output ('Not compliant: ' + ($problems -join '; ')); exit 1 }
Write-Output 'OK: shared-account auto-logon configured, no blocking leftovers, lock task present.'
exit 0
