# WinBoat Helios kit: hotfix for the prebuilt Helios GPU driver (helios_kmd_render.sys).
#
# The driver maps GPU memory into apps with whatever CPU caching the Vulkan driver
# asks for, even when the host says that memory is write-combined. On Intel iGPUs
# without a shared last-level cache (Meteor Lake, Arrow Lake, Lunar Lake) the GPU
# does not snoop CPU caches, so a cached mapping never sees GPU writes: Vulkan fences
# never signal, apps and dwm.exe lose their GPU device, and the Looking Glass display
# driver hangs and is restarted over and over (black screen). On NVIDIA and AMD hosts
# the fix changes nothing.
#
# Source fix: Coletronix/helios, branch fix/map-blob-host-cache ("never map a blob
# more cached than the host's map_info"). This script applies the same rule to the
# prebuilt driver: the MAP_BLOB escape always uses the host's caching mode. It
# changes one 14-byte instruction sequence, refuses to touch any other build, and
# re-signs the file with a local test-signing certificate (Helios already needs
# test-signing). The original file is kept; -Revert puts it back.
#
# Takes effect at the next Windows restart.
#
#   powershell -ExecutionPolicy Bypass -File Fix-HeliosMapCache.ps1 [-Revert] [-Check]
param([switch]$Revert, [switch]$Check)

$ErrorActionPreference = 'Stop'
$Root = Join-Path $env:ProgramData 'WinBoatHelios'
$BackupDir = Join-Path $Root 'kmd-backup'
$CertSubject = 'CN=WinBoat Helios local hotfix test signing'

# lea eax,[r12-1] / cmp eax,3 / cmovae r12d,[rsp+50h]   (request if valid, else host)
$Original = [byte[]](0x41,0x8D,0x44,0x24,0xFF, 0x83,0xF8,0x03, 0x44,0x0F,0x43,0x64,0x24,0x50)
# mov r12d,[rsp+50h] / 7-byte nop / 2-byte nop          (always the host's mode)
$Patched  = [byte[]](0x44,0x8B,0x64,0x24,0x50, 0x0F,0x1F,0x80,0x00,0x00,0x00,0x00, 0x66,0x90)

function Find-All([byte[]]$hay, [byte[]]$needle) {
    $hits = @()
    $first = $needle[0]
    $i = [Array]::IndexOf($hay, $first)
    while ($i -ge 0 -and $i -le $hay.Length - $needle.Length) {
        $ok = $true
        for ($j = 1; $j -lt $needle.Length; $j++) { if ($hay[$i + $j] -ne $needle[$j]) { $ok = $false; break } }
        if ($ok) { $hits += $i }
        $i = [Array]::IndexOf($hay, $first, $i + 1)
    }
    return , $hits
}

function Get-DriverPath {
    $svc = Get-CimInstance Win32_SystemDriver -Filter "Name='helios_kmd_render'" -ErrorAction SilentlyContinue
    if ($svc -and $svc.PathName) {
        $p = $svc.PathName -replace '^\\\?\?\\', ''
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $c = Get-ChildItem (Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository') -Directory -Filter 'helios_kmd_render.inf_*' |
        Sort-Object LastWriteTime -Descending |
        ForEach-Object { Join-Path $_.FullName 'helios_kmd_render.sys' } |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $c) { throw 'The Helios GPU driver (helios_kmd_render.sys) is not installed.' }
    return $c
}

function Remove-Signature([byte[]]$b) {
    # Drop the (now invalid) Authenticode certificate table so it can be signed afresh.
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    $opt = $pe + 24
    if ([BitConverter]::ToUInt16($b, $opt) -ne 0x20B) { throw 'not a PE32+ image' }
    $dir = $opt + 112 + 4 * 8   # IMAGE_DIRECTORY_ENTRY_SECURITY
    $off = [BitConverter]::ToUInt32($b, $dir)
    $len = [BitConverter]::ToUInt32($b, $dir + 4)
    for ($k = 0; $k -lt 8; $k++) { $b[$dir + $k] = 0 }
    if ($off -gt 0 -and $off + $len -eq $b.Length) {
        $t = New-Object byte[] $off
        [Array]::Copy($b, $t, $off)
        return , $t
    }
    return , $b
}

function Set-PeChecksum([byte[]]$b) {
    # Set-AuthenticodeSignature only adjusts the existing checksum, so make it right first.
    if (-not ('HeliosPeSum' -as [type])) {
        Add-Type -TypeDefinition @'
public static class HeliosPeSum {
    public static uint Compute(byte[] b, int skip) {
        ulong sum = 0;
        for (int i = 0; i < b.Length; i += 2) {
            if (i == skip || i == skip + 2) continue;
            uint w = b[i];
            if (i + 1 < b.Length) w |= (uint)b[i + 1] << 8;
            sum += w;
            sum = (sum & 0xffff) + (sum >> 16);
        }
        sum = (sum & 0xffff) + (sum >> 16);
        return (uint)(sum + (ulong)b.Length);
    }
}
'@
    }
    $ck = [BitConverter]::ToInt32($b, 0x3C) + 24 + 64
    $v = [BitConverter]::GetBytes([HeliosPeSum]::Compute($b, $ck))
    [Array]::Copy($v, 0, $b, $ck, 4)
}

function Get-SigningCert {
    $cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $CertSubject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) } | Select-Object -First 1
    if (-not $cert) {
        $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $CertSubject -CertStoreLocation Cert:\LocalMachine\My `
            -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(10)
    }
    $cer = Join-Path $Root 'helios-hotfix.cer'
    [IO.File]::WriteAllBytes($cer, $cert.Export('Cert'))
    foreach ($store in 'Root', 'TrustedPublisher') {
        if (-not (Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object Thumbprint -eq $cert.Thumbprint)) {
            Import-Certificate -FilePath $cer -CertStoreLocation "Cert:\LocalMachine\$store" | Out-Null
        }
    }
    return $cert
}

function Replace-DriverFile([string]$target, [string]$newFile) {
    # The loaded driver file can be renamed but not overwritten; DriverStore is owned by SYSTEM.
    $dir = Split-Path -Parent $target
    & takeown.exe /f $dir /a | Out-Null
    & icacls.exe $dir /grant '*S-1-5-32-544:F' | Out-Null
    & takeown.exe /f $target /a | Out-Null
    & icacls.exe $target /grant '*S-1-5-32-544:F' | Out-Null
    $old = "$target.replaced-" + (Get-Date -Format 'yyyyMMddHHmmss')
    Rename-Item -LiteralPath $target -NewName (Split-Path -Leaf $old)
    try { Copy-Item -LiteralPath $newFile -Destination $target }
    catch { Rename-Item -LiteralPath $old -NewName (Split-Path -Leaf $target); throw }
    # The renamed copy stays in use until the next restart; a later run deletes it.
    Remove-Item -LiteralPath $old -ErrorAction SilentlyContinue
}

New-Item -ItemType Directory -Force $BackupDir | Out-Null
$path = Get-DriverPath
Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter 'helios_kmd_render.sys.replaced-*' -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue
$bytes = [IO.File]::ReadAllBytes($path)
$orig = Find-All $bytes $Original
$done = Find-All $bytes $Patched
$hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash

if ($Check) {
    if ($done.Count -eq 1 -and $orig.Count -eq 0) { 'applied' } elseif ($orig.Count -eq 1) { 'not-applied' } else { 'unknown-build' }
    exit 0
}

if ($Revert) {
    $backup = Get-ChildItem $BackupDir -Filter 'helios_kmd_render-*.sys' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $backup) { throw "No backup in $BackupDir." }
    if ($done.Count -ne 1) { "The installed driver is not the hotfixed one; nothing to revert."; exit 0 }
    Replace-DriverFile $path $backup.FullName
    "Restored $($backup.Name). Restart Windows to load it."
    exit 0
}

if ($done.Count -eq 1 -and $orig.Count -eq 0) { "Already applied: $path"; exit 0 }
if ($orig.Count -ne 1) {
    "This Helios driver build is not the one the hotfix was made for (pattern found $($orig.Count) times); left unchanged: $path"
    exit 0
}

$backupFile = Join-Path $BackupDir ("helios_kmd_render-$hash.sys")
if (-not (Test-Path -LiteralPath $backupFile)) { Copy-Item -LiteralPath $path -Destination $backupFile }

[Array]::Copy($Patched, 0, $bytes, $orig[0], $Patched.Length)
$bytes = Remove-Signature $bytes
Set-PeChecksum $bytes
$workDir = Join-Path $Root 'kmd-hotfix'
New-Item -ItemType Directory -Force $workDir | Out-Null
$work = Join-Path $workDir 'helios_kmd_render.sys'
[IO.File]::WriteAllBytes($work, $bytes)
$sig = Set-AuthenticodeSignature -FilePath $work -Certificate (Get-SigningCert) -HashAlgorithm SHA256
if ($sig.Status -ne 'Valid') { throw "Signing the patched driver failed: $($sig.StatusMessage)" }

Replace-DriverFile $path $work
"Applied (original kept as $backupFile). Restart Windows to load it."
