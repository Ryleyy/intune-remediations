# Detect_DefaultWallpaper.ps1
# Intune Remediation - detection script (run as SYSTEM, 64-bit, NOT as logged-on user).
# Exit 0 = compliant, exit 1 = run remediation.
#
# Compliant when:
#   1. The image exists locally, is >10 KB and is a real JPEG
#   2. No PersonalizationCSP Desktop* values exist (desktop is not locked)
#   3. Lock screen CSP values match $EnforceLockScreen
#   4. The Default profile has been handled for $Version
#   5. Every SIGNED-IN user hive is in the right state
#      (profiles not signed in are picked up on a later run, once that user signs in):
#      - LOCAL accounts (S-1-5-21-*): wallpaper lock values present and pointing at $ImagePath
#      - ENTRA accounts (S-1-12-1-*): $Version marker present and NO lock values
#
# Keep $ImagePath, $Version and $EnforceLockScreen identical to the remediation script.

$ImagePath         = 'C:\ProgramData\IntuneRemediations\Wallpaper\Company-Wallpaper-v1.jpg'
$Version           = 'v1'
$EnforceLockScreen = $true
$MinBytes          = 10KB
$CspKey            = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
$StateKey          = 'HKLM:\SOFTWARE\Remediations\Wallpaper'
$MarkerSubKey      = 'Software\Remediations\Wallpaper'
$PolicySubKey      = 'Software\Microsoft\Windows\CurrentVersion\Policies\System'
$ActiveDesktopKey  = 'Software\Microsoft\Windows\CurrentVersion\Policies\ActiveDesktop'

$problems = @()

# --- 1. Local image ---
if (-not (Test-Path $ImagePath)) {
    $problems += "Missing image"
}
else {
    $file = Get-Item $ImagePath
    if ($file.Length -lt $MinBytes) { $problems += "Image too small ($($file.Length) bytes)" }
    else {
        $fs = [System.IO.File]::OpenRead($ImagePath)
        try { $hdr = New-Object byte[] 3; [void]$fs.Read($hdr, 0, 3) } finally { $fs.Dispose() }
        if (-not ($hdr[0] -eq 0xFF -and $hdr[1] -eq 0xD8 -and $hdr[2] -eq 0xFF)) { $problems += 'Image not a valid JPEG' }
    }
}

# --- 2 + 3. CSP state ---
$csp = Get-ItemProperty $CspKey -ErrorAction SilentlyContinue
foreach ($n in 'DesktopImagePath', 'DesktopImageUrl', 'DesktopImageStatus') {
    if ($null -ne $csp.$n) { $problems += "Desktop locked by CSP ($n)" ; break }
}
if ($EnforceLockScreen) {
    if ($csp.LockScreenImagePath -ne $ImagePath -or "$($csp.LockScreenImageStatus)" -ne '1') {
        $problems += "Lock screen not pinned (Path='$($csp.LockScreenImagePath)', Status='$($csp.LockScreenImageStatus)')"
    }
}
else {
    if ($null -ne $csp.LockScreenImagePath -or $null -ne $csp.LockScreenImageUrl) {
        $problems += 'Lock screen still set by CSP'
    }
}

# --- 4. Default profile ---
$state = (Get-ItemProperty $StateKey -Name DefaultHive -ErrorAction SilentlyContinue).DefaultHive
if ($state -ne $Version) { $problems += "Default profile not handled for $Version" }

# --- 5. Signed-in users ---
$loaded = Get-ChildItem 'Registry::HKEY_USERS' |
          Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' }
foreach ($u in $loaded) {
    $sid  = $u.PSChildName
    $root = "Registry::HKEY_USERS\$sid"
    $pol  = Get-ItemProperty "$root\$PolicySubKey"     -ErrorAction SilentlyContinue
    $ad   = Get-ItemProperty "$root\$ActiveDesktopKey" -ErrorAction SilentlyContinue

    if ($sid -like 'S-1-5-21-*') {
        # Local account: must be locked
        if ($pol.Wallpaper -ne $ImagePath -or "$($ad.NoChangingWallPaper)" -ne '1') {
            $problems += "Local user $sid not locked"
        }
    }
    else {
        # Entra account: soft default handled, no lock
        $m = (Get-ItemProperty "$root\$MarkerSubKey" -Name Applied -ErrorAction SilentlyContinue).Applied
        if ($m -ne $Version) { $problems += "Entra user $sid not handled" }
        if ($null -ne $pol.Wallpaper -or $null -ne $ad.NoChangingWallPaper) { $problems += "Entra user $sid has wallpaper lock" }
    }
}

if ($problems) { Write-Output ('NEEDS FIX: ' + ($problems -join '; ')); exit 1 }

Write-Output "OK: company wallpaper $Version - local users locked, Entra users default; lock screen enforced=$EnforceLockScreen"
exit 0
