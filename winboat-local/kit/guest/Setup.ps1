# WinBoat Helios kit, Windows side. Started by Setup.cmd (elevated).
#
# 1. Copies the kit to C:\ProgramData\WinBoatHelios\kit.
# 2. Runs HeliosSetup.exe in WinBoat's unattended mode. It turns on test-signing
#    (restart), installs the Helios GPU driver at the next startup (restart).
# 3. A startup task (this script with -Resume) waits for that, restarts Windows
#    when Helios asks for it, then installs the Looking Glass display driver.
# The Linux side (install.sh) notices when Looking Glass starts and finishes up.
param([switch]$Resume)

$ErrorActionPreference = 'Stop'
$Root = Join-Path $env:ProgramData 'WinBoatHelios'
$Kit = Join-Path $Root 'kit'
$LogPath = Join-Path $Root 'setup.log'
$TaskName = 'WinBoatHeliosSetup'
$HeliosStatusPath = Join-Path $env:ProgramData 'Helios\provisioning-status.json'
$HeliosTask = 'HeliosGraphicsProvisioning'
$LgDir = Join-Path $env:ProgramFiles 'Looking Glass (IDD)'

New-Item -ItemType Directory -Force $Root | Out-Null
function Log([string]$m) {
    $line = "{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
    Add-Content -LiteralPath $LogPath -Value $line
    Write-Host $m
}
function Get-HeliosStatus {
    if (Test-Path -LiteralPath $HeliosStatusPath) {
        try { return (Get-Content -LiteralPath $HeliosStatusPath -Raw | ConvertFrom-Json) } catch { }
    }
    return $null
}
function Notify([string]$m) {
    # Leave a note on the desktop for the user (the startup task has no window).
    Set-Content -LiteralPath (Join-Path $env:PUBLIC 'Desktop\WinBoat Helios setup.txt') -Value $m
    Log $m
}
function Restart-Soon([string]$why) {
    $countFile = Join-Path $Root 'restarts.txt'
    $n = 0; if (Test-Path -LiteralPath $countFile) { $n = [int](Get-Content -LiteralPath $countFile -Raw) }
    if ($n -ge 4) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
        Notify "WinBoat Helios setup stopped after $n restarts without progress ($why). Logs: C:\ProgramData\Helios\logs and $LogPath"
        return
    }
    Set-Content -LiteralPath $countFile -Value ($n + 1)
    Log "Restarting Windows: $why"
    & shutdown.exe /r /t 30 /c "WinBoat Helios setup: $why. Restarting in 30 seconds."
}

function Get-Setting([string]$name) {
    $ini = Join-Path $Kit 'settings.ini'
    if (-not (Test-Path -LiteralPath $ini)) { return $null }
    foreach ($line in Get-Content -LiteralPath $ini) {
        if ($line -match "^\s*$name\s*=(.*)$") { return $Matches[1].Trim() }
    }
    return $null
}

function Set-AutoLogon {
    # Looking Glass's helper runs in the signed-in console session, so Windows must sign in by itself.
    # install.sh passes WinBoat's own username/password (from its compose file).
    $user = Get-Setting 'Username'; $pass = Get-Setting 'Password'
    $k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    if ($user -and $null -ne $pass) {
        Set-ItemProperty $k AutoAdminLogon '1'
        Set-ItemProperty $k DefaultUserName $user
        Set-ItemProperty $k DefaultPassword $pass
        Set-ItemProperty $k DefaultDomainName $env:COMPUTERNAME
        Remove-ItemProperty $k AutoLogonCount -ErrorAction SilentlyContinue
        Log "Automatic sign-in set for $user"
    }
    $ini = Join-Path $Kit 'settings.ini'
    if (Test-Path -LiteralPath $ini) {
        (Get-Content -LiteralPath $ini) | Where-Object { $_ -notmatch '^\s*Password\s*=' } | Set-Content -LiteralPath $ini
    }
}

function Get-Resolution {
    $r = Get-Setting 'Resolution'
    if ($r -match '^\d+x\d+$') { return $r }
    return '1920x1080'
}

function Install-HeliosHotfix {
    # Fixes GPU hangs on Intel iGPUs without a shared cache (see Fix-HeliosMapCache.ps1).
    # Loads at the next restart, which install.sh's final step does anyway.
    $fix = Join-Path $Kit 'Fix-HeliosMapCache.ps1'
    if (-not (Test-Path -LiteralPath $fix)) { return }
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $out = & $ps -NoProfile -ExecutionPolicy Bypass -File $fix 2>&1 | Out-String
    Log ("Helios driver hotfix: " + $out.Trim())
}

function Install-LookingGlass {
    Log 'Installing the IVSHMEM driver (shared memory for Looking Glass)'
    $out = & pnputil.exe /add-driver (Join-Path $Kit 'LookingGlass\ivshmem\ivshmem.inf') /install 2>&1 | Out-String
    Log $out.Trim()

    Log 'Installing the Looking Glass display driver'
    if (Test-Path -LiteralPath (Join-Path $LgDir 'LGIddInstall.exe')) {
        & sc.exe stop LGIddHelper 2>&1 | Out-Null
        Start-Sleep -Seconds 2
        & (Join-Path $LgDir 'LGIddInstall.exe') uninstall 2>&1 | Out-Null
    }
    New-Item -ItemType Directory -Force $LgDir | Out-Null
    Copy-Item -Force (Join-Path $Kit 'LookingGlass\*') $LgDir -Exclude 'ivshmem'

    # The driver is test-signed with the certificate in its catalog: trust it.
    $sig = Get-AuthenticodeSignature (Join-Path $LgDir 'lgidd.cat')
    if (-not $sig.SignerCertificate) { throw 'lgidd.cat has no signer certificate' }
    $cer = Join-Path $Root 'looking-glass-idd.cer'
    [IO.File]::WriteAllBytes($cer, $sig.SignerCertificate.Export('Cert'))
    foreach ($store in 'Root', 'TrustedPublisher') {
        Import-Certificate -FilePath $cer -CertStoreLocation "Cert:\LocalMachine\$store" | Out-Null
    }

    $res = Get-Resolution
    $rk = 'HKLM:\SOFTWARE\LookingGlass\IDD'
    New-Item -Force $rk -ErrorAction SilentlyContinue | Out-Null
    # Render on the Helios GPU; Helios D3D12 can't open the IddCx surface, so use D3D11 readback.
    New-ItemProperty -Force $rk -Name HeliosRenderAdapter -PropertyType DWord -Value 1 | Out-Null
    New-ItemProperty -Force $rk -Name D3D11Readback -PropertyType DWord -Value 1 | Out-Null
    New-ItemProperty -Force $rk -Name ExtraMode -PropertyType String -Value "$res@60*" | Out-Null
    Log "Looking Glass resolution: $res"

    # LGIddInstall can fail without printing anything (it used to crash while scanning
    # devices), so check its exit code and that the device exists; retry once.
    foreach ($attempt in 1, 2) {
        Push-Location $LgDir
        try { $out = & .\LGIddInstall.exe install 2>&1 | Out-String; $code = $LASTEXITCODE } finally { Pop-Location }
        Log ("LGIddInstall exit code {0}: {1}" -f $code, $out.Trim())
        $dev = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.HardwareID -contains 'Root\LGIdd' }
        if ($dev) { break }
        Log "Looking Glass display device is missing after attempt $attempt"
        Start-Sleep -Seconds 3
    }
    if (-not $dev) {
        Log 'Error: the Looking Glass display driver did not install; Looking Glass will show no picture.'
    }

    # The Looking Glass helper needs a signed-in console session; WinBoat sets up autologon.
    $wl = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    if ($wl.AutoAdminLogon -ne '1') {
        Log 'Warning: automatic sign-in is off; Looking Glass shows the desktop only after you sign in.'
    }
    & powercfg.exe /change monitor-timeout-ac 0
    & powercfg.exe /change standby-timeout-ac 0

    $ret = Join-Path $Root 'Return to Looking Glass.cmd'
    Copy-Item -Force (Join-Path $Kit 'Return to Looking Glass.cmd') $ret
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $env:PUBLIC 'Desktop\Return to Looking Glass.lnk'))
    $lnk.TargetPath = $ret
    $lnk.IconLocation = (Join-Path $LgDir 'icon.ico')
    $lnk.Description = 'Move this Windows session back to the Looking Glass display after using WinBoat apps (RDP)'
    $lnk.Save()

    Start-Sleep -Seconds 8
    $svc = Get-Service LGIddHelper -ErrorAction SilentlyContinue
    Log ("LGIddHelper service: " + $(if ($svc) { $svc.Status } else { 'missing' }))
}

function Finish-Setup {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Set-Content -LiteralPath (Join-Path $Root 'done.txt') -Value (Get-Date -Format o)
    Remove-Item -LiteralPath (Join-Path $env:PUBLIC 'Desktop\WinBoat Helios setup.txt') -ErrorAction SilentlyContinue
    Log 'All done. Back on Linux, the installer finishes by itself (or run ./install.sh finish).'
}

function Register-ResumeTask {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$Kit\Setup.ps1`" -Resume"
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
        -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
}

function Step {
    # One step of the state machine; returns after scheduling a restart or finishing.
    $st = Get-HeliosStatus
    $status = if ($st) { [string]$st.status } else { '' }
    Log "Helios status: '$status'"
    switch ($status) {
        'finished' {
            Install-HeliosHotfix
            Install-LookingGlass
            Finish-Setup
            return
        }
        'driver-restart-required' { Restart-Soon 'the GPU driver is installed'; return }
        'test-signing-restart-required' { Restart-Soon 'test-signing was turned on'; return }
        'failed' {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
            Notify ("Helios driver setup failed: " + $st.message + "`r`nLogs: C:\ProgramData\Helios\logs and $LogPath")
            return
        }
    }
    Notify "Helios driver setup did not report progress (status '$status'). See $LogPath."
}

if ($Resume) {
    Log '--- startup task'
    # Helios's own startup task does the driver work this boot; wait for it.
    $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime()
    $deadline = (Get-Date).AddMinutes(20)
    while ((Get-Date) -lt $deadline) {
        $st = Get-HeliosStatus
        $status = if ($st) { [string]$st.status } else { '' }
        $fresh = $false
        if ($st -and $st.updatedAtUtc) {
            try { $fresh = ([DateTimeOffset]::Parse([string]$st.updatedAtUtc)).UtcDateTime -gt $boot } catch { }
        }
        $task = Get-ScheduledTask -TaskName $HeliosTask -ErrorAction SilentlyContinue
        $running = $task -and $task.State -eq 'Running'
        if ($status -eq 'finished' -or $status -eq 'failed') { break }
        if ($fresh -and -not $running -and $status -eq 'driver-restart-required') { break }
        if (-not $task) { break }
        Start-Sleep -Seconds 10
    }
    try { Step } catch { Notify ("WinBoat Helios setup error: " + $_.Exception.Message + "`r`nSee $LogPath"); throw }
    exit 0
}

# ---- interactive run (Setup.cmd)
Log '--- WinBoat Helios setup'
$src = $PSScriptRoot
if (-not $src.Equals($Kit, [StringComparison]::OrdinalIgnoreCase)) {
    Log "Copying the kit to $Kit"
    if (Test-Path -LiteralPath $Kit) { Remove-Item -LiteralPath $Kit -Recurse -Force }
    New-Item -ItemType Directory -Force $Kit | Out-Null
    Copy-Item -Path (Join-Path $src '*') -Destination $Kit -Recurse -Force
}
$secureBoot = $false
try { $secureBoot = [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } catch { $secureBoot = $false }
if ($secureBoot) {
    throw 'Secure Boot is on in this VM. The Helios driver is test-signed, so Secure Boot has to be off.'
}
Set-AutoLogon

$st = Get-HeliosStatus
if ($st -and $st.status -eq 'finished') {
    Log 'Helios is already installed; installing Looking Glass.'
    Install-HeliosHotfix
    Install-LookingGlass
    Finish-Setup
    exit 0
}

Register-ResumeTask
Log 'Running the Helios GPU driver installer (a few minutes)...'
$heliosLog = Join-Path $Root 'helios-setup.log'
$p = Start-Process -FilePath (Join-Path $Kit 'HeliosSetup.exe') -ArgumentList '--silent', '--automatic', '--log', "`"$heliosLog`"" -Wait -PassThru
Log "HeliosSetup.exe exit code $($p.ExitCode)"
if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) {
    if (Test-Path $heliosLog) { Get-Content $heliosLog -Tail 30 | ForEach-Object { Write-Host "  $_" } }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    throw "The Helios installer failed (exit $($p.ExitCode)); full log: $heliosLog"
}
Write-Host ''
Write-Host 'Windows will now restart (twice). The rest happens by itself; you can close this window.' -ForegroundColor Green
Step
