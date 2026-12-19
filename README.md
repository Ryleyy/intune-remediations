# Intune Remediations

PowerShell detection and remediation pairs I wrote and run in production with Microsoft Intune Remediations. I use them to manage about 150 Windows devices across 24 sites for an agricultural cooperative.

The scripts are cleaned up for public use. Company names, accounts, subnets, URLs and secrets are replaced with placeholders, so check the config block at the top of each script before you deploy it.

## How to use

- Each folder has a `Detect.ps1` and a `Remediate.ps1`. In Intune, go to **Devices > Scripts and remediations > Create** and upload both.
- Unless a script says otherwise, run it as **SYSTEM** in **64-bit PowerShell** with signature checks off.
- Detection exits `0` when the device is compliant and `1` when the remediation should run.
- Config values sit at the top of each script. Keep them identical in both files.
- Logs and helper files go to `C:\ProgramData\IntuneRemediations\`.
- Test on a pilot group before you assign anything widely.

## Scripts

| Folder | What it does | Before you deploy |
| --- | --- | --- |
| `windows-update/remove-legacy-wu-policy` | Removes leftover `NoAutoUpdate`, `AUOptions` and WSUS policy values that block Windows Update for Business rings and Autopatch. Only deletes those specific values. | Nothing |
| `maintenance/weekly-restart` | Schedules a Saturday 2 AM restart with a 5-minute warning. Skips the restart if the PC booted in the last 12 hours, and runs on the next wake if the PC was off. | Change the day and time if needed |
| `security/remove-windows-hello-containers` | Removes every Windows Hello (NGC) container on the device, for tenants that don't use Windows Hello for Business. | **Destructive:** deletes PINs, biometrics and passkeys stored on the device |
| `fortinet/forticlient-ems-reregister` | Finds FortiClient endpoints stuck on "Azure Token Required" and re-registers them to EMS with a no-verification invitation. | Set `$InviteCode` |
| `kiosk/assigned-access-autologon-repair` | Repairs Assigned Access kiosk auto-logon (`kioskUser0`) when leftover DeviceLock or EAS policy values, a tenant domain hint or a stuck password flag break it. Rebuilds the account from the Intune kiosk XML when needed. | Nothing |
| `kiosk/shared-account-autologon` | Sets up auto-logon for a local shared account by storing the password as the LSA `DefaultPassword` secret (the same method as Sysinternals Autologon), then locks the session. | Set `$AutoLogonUser` and `$Password`, and read the security notes |
| `kiosk/display-off-schedule` | Turns the display off overnight on always-on PCs without letting them sleep, with longer hours in the fall. | Change the hours if needed |
| `network/set-network-profiles-private` | Sets desktop Ethernet and company Wi-Fi network profiles to Private, matched by SSID pattern and gateway prefix. | Set `$WifiPatterns` and `$GatewayPrefixes` |
| `branding/default-wallpaper` | Sets a company wallpaper: locked for local accounts, a one-time default for Entra users, and an optional locked lock screen. | Set `$SourceUrl` |
| `dell/remove-dell-command-update` | Silently removes every Dell Command \| Update variant. Useful when Windows Update handles drivers. | Nothing |
| `dell/remove-dell-optimizer` | Removes Dell Optimizer, both the Win32 components and the MSIX app. | Nothing |
| `patching/install-out-of-band-kb` | Installs one specific KB through the Windows Update Agent and falls back to an MSU download. Built for urgent fixes held back by update ring deferrals. | Set `$KB`, `$KBNum`, the target builds and `$MsuUrl` |

## Security notes

- Never put real passwords, invitation codes or keys in a public copy of these scripts.
- Intune caches remediation scripts on each device, so anything hard-coded in them can be read by local administrators.
- `shared-account-autologon` needs the password in the script. Only use it for a low-privilege, non-admin account on dedicated shared PCs, and give that account a password you don't use anywhere else.

## License

[MIT](LICENSE)
