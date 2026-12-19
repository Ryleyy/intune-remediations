# Intune Remediation - DETECTION
# Detects any Windows Hello (NGC) containers on the device.
# Run as SYSTEM, 64-bit PowerShell. Read-only.
# Exit 1 = Hello container found (non-compliant), Exit 0 = clean.

$found = @()

# 1. PIN credential provider registrations (one subkey per user SID with a Hello PIN)
$pinKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{D6886603-9D2F-4EB2-B667-1971041FA96B}'
if (Test-Path $pinKey) {
    $sids = Get-ChildItem $pinKey -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -like 'S-1-*' }
    foreach ($s in $sids) { $found += "PIN registration: $($s.PSChildName)" }
}

# 2. NGC folder contents
$ngc = 'C:\Windows\ServiceProfiles\LocalService\AppData\Local\Microsoft\Ngc'
if (Test-Path $ngc) {
    try {
        $items = Get-ChildItem $ngc -Force -ErrorAction Stop
        if ($items) { $found += "NGC folder has $($items.Count) item(s)" }
    } catch {
        # Access denied usually means the folder is populated and still has default ACLs
        $found += "NGC folder present but not readable: $($_.Exception.Message)"
    }
}

if ($found.Count -gt 0) {
    Write-Output ("Hello container found - " + ($found -join '; '))
    exit 1
}

Write-Output "No Hello containers found"
exit 0
