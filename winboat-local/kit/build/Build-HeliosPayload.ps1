$ErrorActionPreference = 'Stop'
$b = 'C:\hb\kit\payload'
if (Test-Path $b) { Remove-Item $b -Recurse -Force }
$p = "$b\payload"
New-Item -ItemType Directory -Force "$p\driver","$p\mesa\x86","$p\opencl","$p\loaders\x86","$b\licenses" | Out-Null
Copy-Item \\host.lan\Data\winboat-xfer\packaging\*.ps1 $b
$d = 'C:\hb\out\driver'
foreach ($f in 'helios_kmd_render.inf','helios_kmd_render.sys','helios_kmd_render.cat','helios_umd.dll','helios_umd12.dll','helios_umd32.dll','helios_umd12_32.dll') { Copy-Item "$d\$f" "$p\driver\" }
Copy-Item "$d\helios-dev-test.cer" $b
if (Test-Path "$d\licenses") { Copy-Item "$d\licenses\*" "$b\licenses" -Recurse }
# Mesa, loaders and CLVK: the tested set from the original bundle (installed 12-12 00:09),
# not the later C:\hb\build rebuild, which was never deployed.
Copy-Item C:\hb\bundle\payload\mesa\* "$p\mesa" -Recurse -Force
Copy-Item C:\hb\bundle\payload\loaders\* "$p\loaders" -Recurse -Force
Copy-Item C:\hb\bundle\payload\opencl\* "$p\opencl" -Recurse -Force
Copy-Item C:\hb\bundle\licenses\* "$b\licenses" -Recurse -Force
$version = ((Select-String -Path "$p\driver\helios_kmd_render.inf" -Pattern '^DriverVer\s*=\s*[^,]+,\s*(\S+)').Matches[0].Groups[1].Value)
$files = Get-ChildItem $b -Recurse -File | ? { $_.Name -ne 'manifest.json' } | % {
  [ordered]@{ path = $_.FullName.Substring($b.Length + 1).Replace('\','/'); sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash; size = $_.Length } }
$manifest = [ordered]@{
  schemaVersion = 1; architecture = 'x64'; packageId = "helios-$version-local"; version = $version
  publisher = 'WinBoat'
  signing = [ordered]@{ mode = 'test'; certificate = 'helios-dev-test.cer' }
  components = [ordered]@{ mesa = [ordered]@{ vulkanApiVersion = '1.4.352' } }
  files = @($files)
}
$manifest | ConvertTo-Json -Depth 6 | Set-Content "$b\manifest.json" -Encoding UTF8
"bundle version $version, $($files.Count) files"
Get-ChildItem $b -Recurse -File | Select @{n='p';e={$_.FullName.Substring($b.Length+1)}},Length | Format-Table -Auto | Out-String -Width 200
