$ErrorActionPreference = 'Continue'
$dst = 'C:\Program Files\Looking Glass (IDD)'
$new = 'C:\hb\src\lg\idd\x64\Release\LGIdd'
"== stop + uninstall old IDD"
sc.exe stop LGIddHelper | Out-Null
Start-Sleep 2
if (Test-Path "$dst\LGIddInstall.exe") { & "$dst\LGIddInstall.exe" uninstall 2>&1 | Out-String }
sc.exe delete LGIddHelper | Out-Null
Get-Process LGIddHelper -ErrorAction SilentlyContinue | Stop-Process -Force
"== drivers left in store"
pnputil /enum-drivers | Select-String -Context 1,0 'lgidd.inf' | Out-String

"== trust signer of new catalog"
$sig = Get-AuthenticodeSignature "$new\lgidd.cat"
"cat signer: $($sig.SignerCertificate.Subject) $($sig.SignerCertificate.Thumbprint) status=$($sig.Status)"
$cer = 'C:\hb\lgidd-build-signer.cer'
[IO.File]::WriteAllBytes($cer, $sig.SignerCertificate.Export('Cert'))
certutil -f -addstore Root $cer | Select -Last 1
certutil -f -addstore TrustedPublisher $cer | Select -Last 1

"== copy files"
New-Item -ItemType Directory -Force $dst | Out-Null
Copy-Item -Force "$new\*" $dst

"== settings"
$rk = 'HKLM:\SOFTWARE\LookingGlass\IDD'
New-Item -Force -ErrorAction SilentlyContinue $rk | Out-Null
New-ItemProperty -Force $rk -Name HeliosRenderAdapter -PropertyType DWord -Value 1 | Out-Null
New-ItemProperty -Force $rk -Name D3D11Readback -PropertyType DWord -Value 1 | Out-Null
Get-ItemProperty $rk | Format-List | Out-String

"== install"
Remove-Item 'C:\ProgramData\Looking Glass (IDD)\looking-glass-idd.txt' -ErrorAction SilentlyContinue
& "$dst\LGIddInstall.exe" install 2>&1 | Out-String
Start-Sleep 8
Get-Service LGIddHelper -ErrorAction SilentlyContinue | Format-Table -AutoSize | Out-String
Get-PnpDevice -PresentOnly | ? { $_.FriendlyName -match 'Looking|IVSHMEM|Helios' -or $_.Class -eq 'Display' } | Select Status,Class,FriendlyName,InstanceId | Format-Table -AutoSize | Out-String -Width 250
