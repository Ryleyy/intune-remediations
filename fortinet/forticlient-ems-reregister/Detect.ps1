# Win - REM - FortiClient - D - Re-register EMS Invite - v1.0
# DETECTION script (run as SYSTEM, 64-bit PowerShell)
# Flags only clients stuck on the Domain-verified invite ("Azure Token Required").
# Healthy registered clients exit 0 and are never touched.

$log = 'C:\Program Files\Fortinet\FortiClient\logs\trace\FortiESNAC_1.log'

if (-not (Test-Path 'C:\Program Files\Fortinet\FortiClient\FortiESNAC.exe')) {
    Write-Output 'FortiClient not installed'
    exit 0
}
if (-not (Test-Path $log)) {
    Write-Output 'No ESNAC log yet'
    exit 0
}

try {
    $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
    $null = $fs.Seek(-[Math]::Min($fs.Length, 1MB), 'End')
    $sr = New-Object IO.StreamReader($fs)
    $tail = $sr.ReadToEnd()
    $sr.Close()
} catch {
    Write-Output "Could not read ESNAC log: $($_.Exception.Message)"
    exit 0
}

$last = ($tail -split "`n") | Where-Object { $_ -match 'Endpoint state:' } | Select-Object -Last 1

if ($last -match 'Azure Token Required') {
    Write-Output "Stuck: $($last.Trim())"
    exit 1
}

Write-Output "OK: $($last.Trim())"
exit 0
