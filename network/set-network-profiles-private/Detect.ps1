# Intune Remediation - DETECTION
# Flags desktop Ethernet, active company Wi-Fi, or stored company Wi-Fi profiles that aren't Private.
# Run as SYSTEM, 64-bit PowerShell. Read-only. Exit 1 = needs remediation.

# ===== Config (keep identical in both scripts) =====
$WifiPatterns        = @('Corp-WiFi*')   # SSID/profile name matches, wildcards OK, case-insensitive
$EthernetDesktopOnly = $true                      # $true = Ethernet rule only on non-portable chassis
$GatewayPrefixes     = @(                         # active Wi-Fi only flipped when the gateway is on a company site LAN (/24s); empty @() = skip check
    '10.10.1.', '10.10.2.', '192.168.50.'           # example prefixes - replace with your site LANs
)
# ====================================================

$ProfilesKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\NetworkList\Profiles'

function Test-IsDesktop {
    $portable = 8,9,10,11,14,30,31,32   # Portable, Laptop, Notebook, Handheld, Sub-notebook, Tablet, Convertible, Detachable
    $types = (Get-CimInstance Win32_SystemEnclosure).ChassisTypes
    -not ($types | Where-Object { $_ -in $portable })
}

function Test-WifiName([string]$Name) {
    foreach ($pat in $WifiPatterns) { if ($Name -like $pat) { return $true } }
    return $false
}

function Test-SiteGateway([int]$IfIndex) {
    if (-not $GatewayPrefixes) { return $true }
    $gw = (Get-NetIPConfiguration -InterfaceIndex $IfIndex -ErrorAction SilentlyContinue).IPv4DefaultGateway.NextHop
    foreach ($p in $GatewayPrefixes) { if ($gw -like "$p*") { return $true } }
    return $false
}

# Active connections that should be Private
function Get-TargetProfiles {
    $isDesktop = Test-IsDesktop
    $adapters  = Get-NetAdapter -Physical -ErrorAction SilentlyContinue   # skips VPN/virtual adapters
    foreach ($p in Get-NetConnectionProfile -ErrorAction SilentlyContinue) {
        if ($p.NetworkCategory -eq 'DomainAuthenticated') { continue }
        $a = $adapters | Where-Object ifIndex -eq $p.InterfaceIndex
        if (-not $a) { continue }

        $match = $false
        if ($a.PhysicalMediaType -eq '802.3' -and ($isDesktop -or -not $EthernetDesktopOnly)) { $match = $true }
        if ($a.PhysicalMediaType -eq 'Native 802.11' -and (Test-WifiName $p.Name) -and (Test-SiteGateway $p.InterfaceIndex)) { $match = $true }
        if ($match) { $p }
    }
}

# Stored company Wi-Fi profiles from other sites that are still Public (Category 0)
function Get-StoredPublicProfiles {
    Get-ChildItem $ProfilesKey -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ItemProperty $_.PSPath } |
        Where-Object { $_.Category -eq 0 -and (Test-WifiName $_.ProfileName) }
}

$needsFix = @(Get-TargetProfiles | Where-Object { $_.NetworkCategory -ne 'Private' })
$stored   = @(Get-StoredPublicProfiles)

if ($needsFix.Count -or $stored.Count) {
    $parts = @()
    if ($needsFix.Count) { $parts += "Active: " + (($needsFix | ForEach-Object { "$($_.Name) [$($_.InterfaceAlias)] = $($_.NetworkCategory)" }) -join ', ') }
    if ($stored.Count)   { $parts += "Stored Public: " + (($stored | ForEach-Object { $_.ProfileName }) -join ', ') }
    Write-Output ("Not Private - " + ($parts -join '; '))
    exit 1
}
Write-Output "Compliant"
exit 0
