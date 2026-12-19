# Remediate-SharedAutoLogon.ps1  (v1.0)
# Intune Remediation - REMEDIATION. Run as SYSTEM, 64-bit PowerShell.
# Sets up a shared PC to auto-login as the local shared account and lock itself after logon.
#   1. Removes DeviceLock / EAS password values and the preferred tenant domain
#      (EAS values make Windows reset AutoAdminLogon=0 at every boot)
#   2. Sets DevicePasswordLessBuildVersion=0
#   3. Shared account: sets the password, never expires, clears "must change password", enables it
#   4. Winlogon: AutoAdminLogon=1, DefaultUserName/DefaultDomainName, removes plaintext
#      DefaultPassword and AutoLogonCount
#   5. Stores the password as the LSA DefaultPassword secret (same as Sysinternals Autologon)
#   6. Registers "Lock After Auto-Logon": at auto-logon, wait 5s, lock the workstation
# Does not reboot - auto-login takes effect at next restart. If Windows still had the EAS
# values loaded, the first reboot can reset AutoAdminLogon once; the next run fixes it.
# Log: C:\ProgramData\IntuneRemediations\SharedAutoLogon\remediation.log

$AutoLogonUser = 'shareduser'
$Password  = '<SET-A-PASSWORD>'   # placeholder - see README before deploying
$TaskName  = 'Lock After Auto-Logon'
$LockDelay = 'PT5S'

if ($Password -eq '<SET-A-PASSWORD>') { Write-Output 'Not configured: set $AutoLogonUser and $Password first.'; exit 1 }

$pmRoot   = 'HKLM:\SOFTWARE\Microsoft\PolicyManager'
$easKey   = 'HKLM:\SYSTEM\CurrentControlSet\Control\EAS\Policies'
$winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$logDir   = 'C:\ProgramData\IntuneRemediations\SharedAutoLogon'
$logFile  = Join-Path $logDir 'remediation.log'

New-Item $logDir -ItemType Directory -Force | Out-Null
function Write-Log($m) { $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m"; Add-Content $logFile $line; Write-Output $m }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AutoLogonLsaW {
    [StructLayout(LayoutKind.Sequential)] struct LSA_UNICODE_STRING { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
    [StructLayout(LayoutKind.Sequential)] struct LSA_OBJECT_ATTRIBUTES { public int Length; public IntPtr RootDirectory; public IntPtr ObjectName; public uint Attributes; public IntPtr SecurityDescriptor; public IntPtr SecurityQualityOfService; }
    [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, uint DesiredAccess, out IntPtr PolicyHandle);
    [DllImport("advapi32.dll")] static extern uint LsaStorePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, ref LSA_UNICODE_STRING PrivateData);
    [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr h);
    static LSA_UNICODE_STRING Make(string s) {
        var u = new LSA_UNICODE_STRING(); u.Buffer = Marshal.StringToHGlobalUni(s);
        u.Length = (ushort)(s.Length * 2); u.MaximumLength = (ushort)(s.Length * 2 + 2); return u;
    }
    public static void Set(string key, string value) {
        var attr = new LSA_OBJECT_ATTRIBUTES(); attr.Length = Marshal.SizeOf(attr);
        IntPtr h; uint st = LsaOpenPolicy(IntPtr.Zero, ref attr, 0x00000020, out h); // POLICY_CREATE_SECRET
        if (st != 0) throw new Exception("LsaOpenPolicy failed: 0x" + st.ToString("X"));
        var k = Make(key); var d = Make(value);
        st = LsaStorePrivateData(h, ref k, ref d);
        Marshal.FreeHGlobal(k.Buffer); Marshal.FreeHGlobal(d.Buffer); LsaClose(h);
        if (st != 0) throw new Exception("LsaStorePrivateData failed: 0x" + st.ToString("X"));
    }
}
'@

try {
    Write-Log "=== Run on $env:COMPUTERNAME ==="

    $u = Get-LocalUser -Name $AutoLogonUser -ErrorAction SilentlyContinue
    if (-not $u) { Write-Log "Local user '$AutoLogonUser' not found - nothing to do."; exit 0 }

    # 1. DeviceLock / tenant domain values in PolicyManager (current + each provider copy)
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
            foreach ($v in ((Get-Item $k).Property | Where-Object { $_ -match $areas[$area] })) {
                Remove-ItemProperty -Path $k -Name $v -ErrorAction SilentlyContinue
                Write-Log "Removed $area value $v ($k)"
            }
        }
    }

    # EAS values
    if (Test-Path $easKey) {
        foreach ($v in (Get-Item $easKey).Property) {
            Remove-ItemProperty -Path $easKey -Name $v -ErrorAction SilentlyContinue
            Write-Log "Removed EAS value $v"
        }
    }

    # Preferred tenant domain policy
    $aadKey = 'HKLM:\SOFTWARE\Policies\Microsoft\AzureADAccount'
    if ((Get-ItemProperty $aadKey -ErrorAction SilentlyContinue).PreferredTenantDomainName) {
        Remove-ItemProperty -Path $aadKey -Name PreferredTenantDomainName -ErrorAction SilentlyContinue
        Write-Log 'Removed PreferredTenantDomainName'
    }

    # 2. Passwordless toggle
    $plKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device'
    if (-not (Test-Path $plKey)) { New-Item $plKey -Force | Out-Null }
    if ((Get-ItemProperty $plKey -ErrorAction SilentlyContinue).DevicePasswordLessBuildVersion -ne 0) {
        Set-ItemProperty -Path $plKey -Name DevicePasswordLessBuildVersion -Value 0 -Type DWord
        Write-Log 'Set DevicePasswordLessBuildVersion=0'
    }

    # 3. Shared account
    $sec = ConvertTo-SecureString $Password -AsPlainText -Force
    Set-LocalUser -Name $AutoLogonUser -Password $sec -PasswordNeverExpires $true
    if (-not $u.Enabled) { Enable-LocalUser -Name $AutoLogonUser; Write-Log "Enabled $AutoLogonUser" }
    $out = & net.exe user $AutoLogonUser /logonpasswordchg:no 2>&1
    Write-Log "Set $AutoLogonUser password, never expires, must-change cleared (net user exit $LASTEXITCODE)"

    # 4. Winlogon
    Set-ItemProperty -Path $winlogon -Name AutoAdminLogon    -Value '1' -Type String
    Set-ItemProperty -Path $winlogon -Name DefaultUserName   -Value $AutoLogonUser -Type String
    Set-ItemProperty -Path $winlogon -Name DefaultDomainName -Value $env:COMPUTERNAME -Type String
    Remove-ItemProperty -Path $winlogon -Name DefaultPassword -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $winlogon -Name AutoLogonCount  -ErrorAction SilentlyContinue
    Write-Log "Winlogon set: AutoAdminLogon=1, $env:COMPUTERNAME\$AutoLogonUser"

    # 5. LSA secret
    [AutoLogonLsaW]::Set('DefaultPassword', $Password)
    Write-Log 'Stored LSA DefaultPassword secret'

    # 6. Lock task
    if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
        $a = New-ScheduledTaskAction -Execute 'rundll32.exe' -Argument 'user32.dll,LockWorkStation'
        $t = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$AutoLogonUser"
        $t.Delay = $LockDelay
        $p = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$AutoLogonUser" -LogonType Interactive
        $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $TaskName -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null
        Write-Log "Registered task '$TaskName'"
    }

    Write-Log 'Done - auto-login applies at next restart.'
    exit 0
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 1
}
