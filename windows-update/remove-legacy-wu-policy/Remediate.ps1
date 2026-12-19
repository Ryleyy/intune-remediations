<#
.SYNOPSIS
    Intune Remediation - REMEDIATION
    Removes leftover legacy Windows Update policy values that disable or restrict
    automatic updates, so WUfB / Autopatch (Intune update rings) take control.

    Only removes the specific values below. Does NOT delete the WindowsUpdate key,
    because Intune/WUfB writes its own values there (e.g. update source policies).

    Exit 0 = cleaned and verified, Exit 1 = values still present
    Run as SYSTEM, 64-bit PowerShell = Yes
#>

$WUKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$AUKey = "$WUKey\AU"

$Removed = @()

function Remove-Value {
    param([string]$Path, [string]$Name)
    if (Test-Path $Path) {
        $val = (Get-ItemProperty -Path $Path -ErrorAction SilentlyContinue).$Name
        if ($null -ne $val) {
            Remove-ItemProperty -Path $Path -Name $Name -Force -ErrorAction SilentlyContinue
            $script:Removed += "$Name=$val"
        }
    }
}

# AU subkey values
Remove-Value -Path $AUKey -Name 'NoAutoUpdate'
Remove-Value -Path $AUKey -Name 'AUOptions'
Remove-Value -Path $AUKey -Name 'UseWUServer'

# Parent key values (WSUS pointers / UI block)
Remove-Value -Path $WUKey -Name 'WUServer'
Remove-Value -Path $WUKey -Name 'WUStatusServer'
Remove-Value -Path $WUKey -Name 'DisableWindowsUpdateAccess'

# Restart Windows Update so it re-reads policy, then kick off a scan
try {
    Restart-Service -Name wuauserv -Force -ErrorAction Stop
} catch {
    # Service may be stopped/demand-start; not fatal
}
Start-Process -FilePath "$env:SystemRoot\System32\UsoClient.exe" -ArgumentList 'StartScan' -WindowStyle Hidden -ErrorAction SilentlyContinue

# Verify
$Remaining = @()
if (Test-Path $AUKey) {
    $au = Get-ItemProperty -Path $AUKey -ErrorAction SilentlyContinue
    if ($null -ne $au.NoAutoUpdate) { $Remaining += 'NoAutoUpdate' }
    if ($null -ne $au.AUOptions)    { $Remaining += 'AUOptions' }
    if ($null -ne $au.UseWUServer)  { $Remaining += 'UseWUServer' }
}
if (Test-Path $WUKey) {
    $wu = Get-ItemProperty -Path $WUKey -ErrorAction SilentlyContinue
    if ($null -ne $wu.WUServer)                   { $Remaining += 'WUServer' }
    if ($null -ne $wu.WUStatusServer)             { $Remaining += 'WUStatusServer' }
    if ($null -ne $wu.DisableWindowsUpdateAccess) { $Remaining += 'DisableWindowsUpdateAccess' }
}

if ($Remaining.Count -gt 0) {
    Write-Output "FAILED - still present: $($Remaining -join ', '). Removed: $($Removed -join '; ')"
    exit 1
}

if ($Removed.Count -gt 0) {
    Write-Output "Removed: $($Removed -join '; ')"
} else {
    Write-Output "Nothing to remove"
}
exit 0
