param([string]$SourceTgz = "\\host.lan\Data\winboat-xfer\lg\src\lg-dx11-legacy.tgz")
$ErrorActionPreference = 'Stop'
$bt = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\BuildTools"
$tsDir = "$bt\MSBuild\Microsoft\VC\v170\Platforms\x64\PlatformToolsets\WindowsUserModeDriver10.0"
$spectre = Get-ChildItem "$bt\VC\Tools\MSVC\*\lib\spectre\x64" -ErrorAction SilentlyContinue
if (-not (Test-Path $tsDir) -or -not $spectre) {
  Write-Host "Installing WDK MSBuild integration + Spectre libs into BuildTools"
  Get-Process MSBuild,vctip,mspdbsrv,VBCSCompiler -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 3
  $inst = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\setup.exe"
  $p = Start-Process $inst -ArgumentList "modify --installPath `"$bt`" --add Component.Microsoft.Windows.DriverKit.BuildTools --add Microsoft.VisualStudio.Component.VC.Runtimes.x86.x64.Spectre --quiet --norestart --nocache" -Wait -PassThru
  Write-Host "vs installer exit $($p.ExitCode)"
}
if (-not (Test-Path $tsDir)) { throw "WindowsUserModeDriver10.0 toolset still missing" }
$src = 'C:\hb\src\lg'
if (Test-Path $src) { Remove-Item -Recurse -Force $src }
New-Item -ItemType Directory -Force $src | Out-Null
tar.exe -xzf $SourceTgz -C $src
if ($LASTEXITCODE) { throw "tar failed" }
# CHeliosSink needs vulkan headers at <src>\..\icd\mesa\include (winboat monorepo layout)
if (-not (Test-Path 'C:\hb\src\icd\mesa\include\vulkan\vulkan.h')) {
  New-Item -ItemType Directory -Force 'C:\hb\src\icd' | Out-Null
  cmd /c mklink /J C:\hb\src\icd\mesa C:\hb\src\mesa
}
$msb = "$bt\MSBuild\Current\Bin\amd64\MSBuild.exe"
Push-Location "$src\idd"
& $msb LGIdd.sln /t:Build /p:Configuration=Release /p:Platform=x64 /m /nodeReuse:false /v:m /nologo
$rc = $LASTEXITCODE
Pop-Location
Write-Host "msbuild exit $rc"
Get-ChildItem -Recurse "$src\idd\x64\Release" -Include *.dll,*.exe,*.inf,*.cat,*.sys | Select FullName,Length | Format-Table -AutoSize | Out-String -Width 300
if ($rc) { exit $rc }
