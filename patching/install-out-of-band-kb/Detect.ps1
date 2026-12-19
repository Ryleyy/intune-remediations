# Detection - install one specific KB out of band (template)
# Example values: KB5137282 (.NET fix for CVE-2026-142748) on Windows 11 24H2 (26100) / 25H2 (26200) / 26H2 (26300)
# Exit 0 = fix installed (compliant), Exit 1 = missing (run remediation)
# Read-only: changes nothing on the device.

$KB    = 'KB5137282'
$Build = [Environment]::OSVersion.Version.Build

if ($Build -notin 26100, 26200, 26300) {
    Write-Output "Build $Build is not 24H2/25H2/26H2 - $KB does not apply, needs a different .NET KB"
    exit 1
}

# 1) Installed hotfix list
$found = Get-HotFix -Id $KB -ErrorAction SilentlyContinue

# 2) Fallback: Windows Update install history (ResultCode 2 = Succeeded)
if (-not $found) {
    try {
        $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        $count = $searcher.GetTotalHistoryCount()
        if ($count -gt 0) {
            $found = $searcher.QueryHistory(0, $count) |
                Where-Object { $_.Title -match $KB -and $_.ResultCode -eq 2 }
        }
    } catch { }
}

if ($found) {
    Write-Output "$KB installed"
    exit 0
} else {
    Write-Output "$KB missing"
    exit 1
}
