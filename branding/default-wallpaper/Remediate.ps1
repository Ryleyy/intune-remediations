# Remediate_DefaultWallpaper.ps1
# Intune Remediation - remediation script (run as SYSTEM, 64-bit, NOT as logged-on user).
#
# Soft default, not a lock:
#   1. Downloads the company image once and keeps a validated local copy.
#   2. Removes any PersonalizationCSP DESKTOP values (those lock the wallpaper).
#   3. Sets the wallpaper in the Default user hive, so new profiles start with it.
#   4. Existing user profiles:
#      - LOCAL accounts (SID S-1-5-21-*): wallpaper is LOCKED to the company image with the per-user
#        "Desktop Wallpaper" policy values (HKCU\...\Policies\System + ActiveDesktop\NoChangingWallPaper).
#        Re-applied every run. Works on Pro and Enterprise.
#      - ENTRA accounts (SID S-1-12-1-*): soft default. The wallpaper is set ONLY if the user is still
#        on a Windows built-in wallpaper; if they picked their own it is left alone. Handled once per
#        $Version (marker in HKCU\Software\Remediations\Wallpaper), so later changes are never overwritten.
#        Any lock values are removed from Entra profiles.
#   5. Lock screen: there is no supported way to set a lock screen default that users can
#      change. $EnforceLockScreen = $true pins it through PersonalizationCSP (users can't change it);
#      $false removes the company lock screen values and leaves Windows' default.
#
# Takes effect at the user's next sign-in (SYSTEM can't refresh a signed-in user's desktop).
# To roll out a new image: bump the file name AND $Version in BOTH scripts.
# Exit 0 = done, exit 1 = failed (Intune retries on the next schedule).

$SourceUrl         = 'https://example.com/wallpaper.jpg'   # <-- direct link to your JPG
$ImagePath         = 'C:\ProgramData\IntuneRemediations\Wallpaper\Company-Wallpaper-v1.jpg'
$Version           = 'v1'
$EnforceLockScreen = $true
$MinBytes          = 10KB
$CspKey            = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
$StateKey          = 'HKLM:\SOFTWARE\Remediations\Wallpaper'
$MarkerSubKey      = 'Software\Remediations\Wallpaper'
$WallpaperFolderPattern  = 'C:\ProgramData\IntuneRemediations\Wallpaper\*'
$PolicySubKey      = 'Software\Microsoft\Windows\CurrentVersion\Policies\System'
$ActiveDesktopKey  = 'Software\Microsoft\Windows\CurrentVersion\Policies\ActiveDesktop'

$ErrorActionPreference = 'Stop'

function Test-Jpeg([string]$Path) {
    if (-not (Test-Path $Path)) { return $false }
    if ((Get-Item $Path).Length -lt $MinBytes) { return $false }
    $fs = [System.IO.File]::OpenRead($Path)
    try { $h = New-Object byte[] 3; [void]$fs.Read($h, 0, 3) } finally { $fs.Dispose() }
    return ($h[0] -eq 0xFF -and $h[1] -eq 0xD8 -and $h[2] -eq 0xFF)
}

function Invoke-Reg([string[]]$RegArgs) {
    $p = Start-Process -FilePath "$env:SystemRoot\System32\reg.exe" -ArgumentList $RegArgs `
         -Wait -PassThru -WindowStyle Hidden
    return $p.ExitCode
}

# True if the value is empty/missing, a Windows built-in wallpaper, or an older company image.
function Test-DefaultWallpaper($Current) {
    if ($null -eq $Current) { return $true }                 # value not written yet
    if ($Current -like '*\Windows\Web\*')     { return $true }
    if ($Current -like '%SystemRoot%\Web\*')  { return $true }
    if ($Current -like $WallpaperFolderPattern)     { return $true }
    return $false                                            # includes '' = user chose a solid colour
}

function Set-WallpaperValues([string]$Root) {
    $desk = "$Root\Control Panel\Desktop"
    if (-not (Test-Path $desk)) { New-Item -Path $desk -Force | Out-Null }
    Set-ItemProperty -Path $desk -Name Wallpaper      -Value $ImagePath -Type String
    Set-ItemProperty -Path $desk -Name WallpaperStyle -Value '10'       -Type String   # Fill
    Set-ItemProperty -Path $desk -Name TileWallpaper  -Value '0'        -Type String
}

# LOCAL accounts: enforce the company wallpaper and block changing it (per-user policy values).
function Set-LockedWallpaper([string]$Root, [string]$Label) {
    Set-WallpaperValues $Root
    foreach ($k in $PolicySubKey, $ActiveDesktopKey) {
        if (-not (Test-Path "$Root\$k")) { New-Item -Path "$Root\$k" -Force | Out-Null }
    }
    Set-ItemProperty -Path "$Root\$PolicySubKey"     -Name Wallpaper           -Value $ImagePath -Type String
    Set-ItemProperty -Path "$Root\$PolicySubKey"     -Name WallpaperStyle      -Value '4'        -Type String  # Fill
    Set-ItemProperty -Path "$Root\$ActiveDesktopKey" -Name NoChangingWallPaper -Value 1          -Type DWord
    Write-Output "$Label : LOCAL account - wallpaper locked to company image"
}

# ENTRA accounts: make sure no lock values are present.
function Clear-WallpaperLock([string]$Root, [string]$Label) {
    foreach ($n in 'Wallpaper', 'WallpaperStyle') {
        if ($null -ne (Get-ItemProperty "$Root\$PolicySubKey" -Name $n -ErrorAction SilentlyContinue)) {
            Remove-ItemProperty -Path "$Root\$PolicySubKey" -Name $n -Force
            Write-Output "$Label : removed wallpaper lock ($n)"
        }
    }
    if ($null -ne (Get-ItemProperty "$Root\$ActiveDesktopKey" -Name NoChangingWallPaper -ErrorAction SilentlyContinue)) {
        Remove-ItemProperty -Path "$Root\$ActiveDesktopKey" -Name NoChangingWallPaper -Force
        Write-Output "$Label : removed NoChangingWallPaper"
    }
}

function Update-UserHive([string]$Root, [string]$Label) {
    Clear-WallpaperLock $Root $Label
    $marker = (Get-ItemProperty "$Root\$MarkerSubKey" -Name Applied -ErrorAction SilentlyContinue).Applied
    if ($marker -eq $Version) { Write-Output "$Label : already handled ($Version)"; return }

    $current = (Get-ItemProperty "$Root\Control Panel\Desktop" -Name Wallpaper -ErrorAction SilentlyContinue).Wallpaper
    if (Test-DefaultWallpaper $current) {
        Set-WallpaperValues $Root
        Write-Output "$Label : set company wallpaper (was '$current')"
    }
    else {
        Write-Output "$Label : kept user's wallpaper '$current'"
    }

    if (-not (Test-Path "$Root\$MarkerSubKey")) { New-Item -Path "$Root\$MarkerSubKey" -Force | Out-Null }
    Set-ItemProperty -Path "$Root\$MarkerSubKey" -Name Applied -Value $Version -Type String
}

# Runs $Action against a hive file, loading it if it isn't already loaded.
function Invoke-OnHive([string]$Sid, [string]$DatPath, [string]$Label, [scriptblock]$Action) {
    if ($Sid -and (Test-Path "Registry::HKEY_USERS\$Sid")) {
        & $Action "Registry::HKEY_USERS\$Sid" $Label
        return
    }
    if (-not (Test-Path $DatPath)) { Write-Output "Skip (no hive): $DatPath"; return }

    $mount = "SLC_$([guid]::NewGuid().ToString('N').Substring(0,8))"
    if ((Invoke-Reg @('load', "HKU\$mount", "`"$DatPath`"")) -ne 0) {
        Write-Output "Skip (hive in use / load failed): $DatPath"; return
    }
    try   { & $Action "Registry::HKEY_USERS\$mount" $Label }
    finally {
        [gc]::Collect(); [gc]::WaitForPendingFinalizers()
        if ((Invoke-Reg @('unload', "HKU\$mount")) -ne 0) { Write-Output "WARN: could not unload HKU\$mount" }
    }
}

try {
    # --- 1. Local copy of the image ---
    if (Test-Jpeg $ImagePath) {
        Write-Output "Image already present: $ImagePath"
    }
    else {
        $folder  = Split-Path $ImagePath -Parent
        $tmpPath = "$ImagePath.download"
        if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }

        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Write-Output "Downloading $SourceUrl"
        Invoke-WebRequest -Uri $SourceUrl -OutFile $tmpPath -UseBasicParsing -TimeoutSec 60

        if (-not (Test-Jpeg $tmpPath)) {
            Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue
            throw 'Downloaded file is missing, too small or not a JPEG'
        }
        Move-Item -Path $tmpPath -Destination $ImagePath -Force
        Write-Output "Saved: $ImagePath ($((Get-Item $ImagePath).Length) bytes)"
    }

    # --- 2. Remove the desktop lock (PersonalizationCSP Desktop* values) ---
    if (Test-Path $CspKey) {
        foreach ($n in 'DesktopImagePath', 'DesktopImageUrl', 'DesktopImageStatus') {
            if ($null -ne (Get-ItemProperty $CspKey -Name $n -ErrorAction SilentlyContinue)) {
                Remove-ItemProperty -Path $CspKey -Name $n -Force
                Write-Output "Removed CSP $n (desktop no longer locked)"
            }
        }
    }

    # --- 3. Lock screen ---
    if ($EnforceLockScreen) {
        if (-not (Test-Path $CspKey)) { New-Item -Path $CspKey -Force | Out-Null }
        Set-ItemProperty -Path $CspKey -Name LockScreenImagePath   -Value $ImagePath -Type String
        Set-ItemProperty -Path $CspKey -Name LockScreenImageUrl    -Value $ImagePath -Type String
        Set-ItemProperty -Path $CspKey -Name LockScreenImageStatus -Value 1          -Type DWord
        Write-Output "Lock screen pinned -> $ImagePath"
    }
    elseif (Test-Path $CspKey) {
        foreach ($n in 'LockScreenImagePath', 'LockScreenImageUrl', 'LockScreenImageStatus') {
            if ($null -ne (Get-ItemProperty $CspKey -Name $n -ErrorAction SilentlyContinue)) {
                Remove-ItemProperty -Path $CspKey -Name $n -Force
                Write-Output "Removed CSP $n (lock screen back to Windows default)"
            }
        }
    }

    # --- 4. Default user hive (new profiles). No marker here, so new users still get the per-user pass. ---
    Invoke-OnHive $null "$env:SystemDrive\Users\Default\NTUSER.DAT" 'Default' {
        param($Root, $Label)
        Set-WallpaperValues $Root
        Write-Output 'Default profile: company wallpaper set for new users'
    }

    # --- 5. Existing user profiles (local S-1-5-21-* and Entra S-1-12-1-*) ---
    $profiles = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' |
                Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-' }
    foreach ($p in $profiles) {
        $sid  = $p.PSChildName
        $path = (Get-ItemProperty $p.PSPath -Name ProfileImagePath).ProfileImagePath
        $label = Split-Path $path -Leaf
        if ($sid -like 'S-1-5-21-*') {
            Invoke-OnHive $sid (Join-Path $path 'NTUSER.DAT') $label {
                param($Root, $Label)
                Set-LockedWallpaper $Root $Label
            }
        }
        else {
            Invoke-OnHive $sid (Join-Path $path 'NTUSER.DAT') $label {
                param($Root, $Label)
                Update-UserHive $Root $Label
            }
        }
    }

    if (-not (Test-Path $StateKey)) { New-Item -Path $StateKey -Force | Out-Null }
    Set-ItemProperty -Path $StateKey -Name DefaultHive -Value $Version -Type String

    Write-Output 'Done. Desktop wallpaper and locks apply at next sign-in.'
    exit 0
}
catch {
    Write-Output "ERROR: $($_.Exception.Message)"
    exit 1
}
