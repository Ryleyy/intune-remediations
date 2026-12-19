<#
    Uninstall-DellOptimizer.ps1
    Removes Dell Optimizer (Win32 InstallShield/MSI components + UWP/MSIX UI package).
    Run as SYSTEM or elevated admin. Safe to re-run; exits 0 if nothing is found.
    Log: C:\ProgramData\IntuneRemediations\Logs\Uninstall-DellOptimizer.log
#>

$ErrorActionPreference = 'Continue'
$LogDir  = 'C:\ProgramData\IntuneRemediations\Logs'
$LogFile = Join-Path $LogDir 'Uninstall-DellOptimizer.log'
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null

function Write-Log($msg) {
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Add-Content -Path $LogFile -Value $line
    Write-Output $line
}

Write-Log "===== Dell Optimizer uninstall start on $env:COMPUTERNAME ====="
$rebootNeeded = $false
$failures     = 0

# --- 1. Stop services/processes so files aren't locked ---
Get-Service -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'DellOptimizer*' -or $_.DisplayName -like 'Dell Optimizer*' } |
    ForEach-Object {
        Write-Log "Stopping service $($_.Name)"
        Stop-Service -Name $_.Name -Force -ErrorAction SilentlyContinue
    }

Get-Process -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessName -like 'DellOptimizer*' -or $_.ProcessName -like 'Dell.Optimizer*' } |
    ForEach-Object {
        Write-Log "Killing process $($_.ProcessName) ($($_.Id))"
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
    }

# --- 2. Win32 uninstall entries (64- and 32-bit hives) ---
$uninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$apps = Get-ItemProperty $uninstallKeys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like 'Dell Optimizer*' }

if (-not $apps) { Write-Log "No Win32 Dell Optimizer entries found." }

foreach ($app in $apps) {
    Write-Log "Found: $($app.DisplayName) $($app.DisplayVersion)"
    $cmd = if ($app.QuietUninstallString) { $app.QuietUninstallString } else { $app.UninstallString }
    if (-not $cmd) { Write-Log "  No uninstall string - skipping"; continue }

    if ($cmd -match 'msiexec') {
        # MSI component
        $guid = [regex]::Match($cmd, '\{[0-9A-Fa-f\-]{36}\}').Value
        $argList = "/x $guid /qn /norestart /l*v `"$LogDir\DellOptimizer_$($guid.Trim('{}')).msi.log`""
        Write-Log "  MSI: msiexec.exe $argList"
        $p = Start-Process msiexec.exe -ArgumentList $argList -Wait -PassThru -WindowStyle Hidden
    }
    else {
        # InstallShield exe, e.g. ...\InstallShield Installation Information\{GUID}\DellOptimizer.exe
        if ($cmd -match '^\s*"([^"]+)"\s*(.*)$') { $exe = $Matches[1]; $existing = $Matches[2] }
        else { $exe = ($cmd -split '\s+', 2)[0]; $existing = ($cmd -split '\s+', 2)[1] }

        if (-not (Test-Path $exe)) { Write-Log "  Uninstaller not found at $exe"; $failures++; continue }

        $argList = '-remove -runfromtemp -silent'
        if ($existing -match 'silent') { $argList = $existing }
        Write-Log "  EXE: `"$exe`" $argList"
        $p = Start-Process -FilePath $exe -ArgumentList $argList -Wait -PassThru -WindowStyle Hidden
    }

    switch ($p.ExitCode) {
        0       { Write-Log "  Success (0)" }
        3010    { Write-Log "  Success, reboot required (3010)"; $rebootNeeded = $true }
        1641    { Write-Log "  Success, reboot initiated (1641)"; $rebootNeeded = $true }
        1605    { Write-Log "  Already gone (1605)" }
        default { Write-Log "  FAILED exit code $($p.ExitCode)"; $failures++ }
    }
}

# --- 3. UWP/MSIX UI package (installed + provisioned) ---
$appx = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like '*DellOptimizer*' }
foreach ($pkg in $appx) {
    Write-Log "Removing Appx $($pkg.PackageFullName) for all users"
    try { Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop }
    catch { Write-Log "  Appx removal failed: $($_.Exception.Message)"; $failures++ }
}

$prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like '*DellOptimizer*' }
foreach ($pp in $prov) {
    Write-Log "Removing provisioned package $($pp.PackageName)"
    try { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -ErrorAction Stop | Out-Null }
    catch { Write-Log "  Provisioned removal failed: $($_.Exception.Message)"; $failures++ }
}

# --- 4. Verify ---
$left = Get-ItemProperty $uninstallKeys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like 'Dell Optimizer*' }
$leftAppx = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like '*DellOptimizer*' }

if ($left)     { $left     | ForEach-Object { Write-Log "STILL PRESENT: $($_.DisplayName)" } }
if ($leftAppx) { $leftAppx | ForEach-Object { Write-Log "STILL PRESENT (Appx): $($_.Name)" } }

if (-not $left -and -not $leftAppx -and $failures -eq 0) {
    Write-Log "Dell Optimizer fully removed. Reboot needed: $rebootNeeded"
    Write-Log "===== End ====="
    if ($rebootNeeded) { exit 3010 } else { exit 0 }
}
else {
    Write-Log "Completed with $failures failure(s) / remnants. Check log."
    Write-Log "===== End ====="
    exit 1
}
