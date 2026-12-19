# Intune Remediation - Remediation
# Silently uninstalls every Dell Command | Update variant (classic and Windows Universal)
$paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
         'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'

$apps = Get-ItemProperty $paths -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Dell Command*Update*' }

if (-not $apps) { Write-Output "Nothing to remove"; exit 0 }

# Stop the service/tray so the uninstall doesn't hang on locked files
Get-Service -Name 'DellClientManagementService' -ErrorAction SilentlyContinue | Stop-Service -Force -ErrorAction SilentlyContinue
Get-Process -Name 'DellCommandUpdate', 'dcu-cli' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

$failed = $false
foreach ($app in $apps) {
    $code = $null
    if ($app.PSChildName -match '^\{[0-9A-F-]{36}\}$') {
        # MSI install - uninstall by product code
        $p = Start-Process msiexec.exe -ArgumentList "/x $($app.PSChildName) /qn /norestart" -Wait -PassThru
        $code = $p.ExitCode
    }
    elseif ($app.QuietUninstallString) {
        $p = Start-Process cmd.exe -ArgumentList "/c $($app.QuietUninstallString)" -Wait -PassThru
        $code = $p.ExitCode
    }
    else {
        Write-Output "No silent uninstall method for $($app.DisplayName)"
        $failed = $true
        continue
    }

    # 0 = success, 3010 = success, reboot required, 1605 = already gone
    if ($code -in 0, 3010, 1605) {
        Write-Output "Removed $($app.DisplayName) $($app.DisplayVersion) (exit $code)"
    } else {
        Write-Output "FAILED $($app.DisplayName) (exit $code)"
        $failed = $true
    }
}

if ($failed) { exit 1 } else { exit 0 }
