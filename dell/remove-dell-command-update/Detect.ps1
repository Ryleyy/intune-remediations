# Intune Remediation - Detection
# Exit 1 = Dell Command | Update found (run remediation), Exit 0 = not installed
$paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
         'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'

$found = Get-ItemProperty $paths -ErrorAction SilentlyContinue |
         Where-Object { $_.DisplayName -like 'Dell Command*Update*' }

if ($found) {
    Write-Output "Found: $(($found.DisplayName | Sort-Object -Unique) -join '; ')"
    exit 1
}
Write-Output "Dell Command | Update not installed"
exit 0
