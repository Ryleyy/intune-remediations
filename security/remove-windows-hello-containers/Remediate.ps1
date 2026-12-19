# Intune Remediation - REMEDIATION
# Removes all Windows Hello (NGC) containers on the device (ALL users).
# Run as SYSTEM, 64-bit PowerShell. Destructive: deletes Hello PINs/biometric
# keys and any passkeys stored on the device. Users should sign out/in or reboot after.

$ErrorActionPreference = 'Continue'
$ngc = 'C:\Windows\ServiceProfiles\LocalService\AppData\Local\Microsoft\Ngc'

# 1. Clear the NGC folder contents
if (Test-Path $ngc) {
    # Take ownership + grant Administrators full control so SYSTEM can delete
    & takeown.exe /f $ngc /r /d y | Out-Null
    & icacls.exe $ngc /grant '*S-1-5-32-544:F' /t /c /q | Out-Null

    Get-ChildItem $ngc -Force -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    $left = Get-ChildItem $ngc -Force -ErrorAction SilentlyContinue
    if ($left) { Write-Output "NGC: $($left.Count) item(s) could not be removed" }
    else       { Write-Output "NGC: cleared" }
}

# 2. Remove per-user PIN credential provider registrations
$pinKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{D6886603-9D2F-4EB2-B667-1971041FA96B}'
if (Test-Path $pinKey) {
    Get-ChildItem $pinKey -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -like 'S-1-*' } |
        ForEach-Object {
            Remove-Item $_.PSPath -Recurse -Force -ErrorAction SilentlyContinue
            Write-Output "Removed PIN registration: $($_.PSChildName)"
        }
}

exit 0
