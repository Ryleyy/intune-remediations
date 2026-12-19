# Remediation - install one specific KB out of band (template)
# Example values: KB5137282 (.NET fix for CVE-2026-142748) on Windows 11 24H2 (26100) / 25H2 (26200) / 26H2 (26300)
# Step 1: ask Windows Update for KB5137282 directly and install it.
# Step 2 (fallback, if WUfB deferral hides it): download the .msu from $MsuUrl and install with wusa.
# Does NOT force a reboot - reports if one is pending.

$KB      = 'KB5137282'
$KBNum   = '5137282'
$MsuUrl  = ''   # <-- paste the x64 .msu download link from catalog.update.microsoft.com (search KB5137282)
$Build   = [Environment]::OSVersion.Version.Build

if ($Build -notin 26100, 26200, 26300) {
    Write-Output "Build $Build not 24H2/25H2/26H2 - $KB not applicable, skipping"
    exit 1
}

# ---- Step 1: Windows Update Agent ----
try {
    $session  = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $searcher.ServerSelection = 2   # Windows Update
    $result   = $searcher.Search("IsInstalled=0 and Type='Software'")

    $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $result.Updates) {
        if ($u.KBArticleIDs -contains $KBNum) {
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$toInstall.Add($u)
        }
    }

    if ($toInstall.Count -gt 0) {
        $dl = $session.CreateUpdateDownloader()
        $dl.Updates = $toInstall
        [void]$dl.Download()

        $inst = $session.CreateUpdateInstaller()
        $inst.Updates = $toInstall
        $r = $inst.Install()

        # ResultCode 2 = Succeeded, 3 = Succeeded with errors
        if ($r.ResultCode -in 2, 3) {
            Write-Output "$KB installed via WU (RebootRequired=$($r.RebootRequired))"
            exit 0
        }
        Write-Output "WU install returned ResultCode $($r.ResultCode) - trying MSU"
    } else {
        Write-Output "$KB not offered by WU (likely deferral) - trying MSU"
    }
} catch {
    Write-Output "WU path failed: $($_.Exception.Message) - trying MSU"
}

# ---- Step 2: MSU fallback ----
if ([string]::IsNullOrWhiteSpace($MsuUrl)) {
    Write-Output "No MsuUrl set - cannot fall back. $KB still missing."
    exit 1
}

$msu = Join-Path $env:windir "Temp\$KB.msu"
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $MsuUrl -OutFile $msu -UseBasicParsing
    $p = Start-Process wusa.exe -ArgumentList "`"$msu`" /quiet /norestart" -Wait -PassThru
    Remove-Item $msu -Force -ErrorAction SilentlyContinue

    switch ($p.ExitCode) {
        0       { Write-Output "$KB installed via MSU"; exit 0 }
        3010    { Write-Output "$KB installed via MSU - reboot required"; exit 0 }
        2359302 { Write-Output "$KB already installed"; exit 0 }
        default { Write-Output "wusa exit code $($p.ExitCode)"; exit 1 }
    }
} catch {
    Write-Output "MSU install failed: $($_.Exception.Message)"
    exit 1
}
