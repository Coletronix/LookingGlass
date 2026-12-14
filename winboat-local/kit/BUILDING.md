# Building the kit

This folder holds the kit's scripts. A full kit also needs these binaries, built as follows:

| Kit path | How it is built |
|---|---|
| `host/helios-windows-6.03.8-pinned-r3.tar.zst` | `docker build -t helios-windows:6.03.8-pinned-r3 -f ../Dockerfile.helios-pinned ..`, then `docker save helios-windows:6.03.8-pinned-r3 \| zstd -12 -o …`, plus a `sha256sum` file next to it. (Renamed whenever the image changes — `-pinned-zap`, `-pinned-uma`, now `-pinned-r3` for the AMD fragment-shading-rate fix — so hosts that loaded an older image pick up the new one.) |
| `host/looking-glass/` | `docker build -f build/lg-client.Dockerfile` with a context holding this repo checkout as `src/`, then copy `/out/.` from the image. It's built on Debian 12 (glibc 2.36) with X11 + Wayland and without `-march=native`. libXpresent, libXss, libXinerama, libsamplerate and nettle 8 are bundled under `lib/` (RPATH `$ORIGIN/lib`). |
| `tools/pylib/yaml/` | The pure-Python files of PyYAML 6.0.x (MIT). Copy `yaml/*.py` and its license; leave out the C extension. |
| `guest/HeliosSetup.exe` | winboat-devenv `installer/`: `cargo build --release` with `RUSTFLAGS=-C target-feature=+crt-static`, then `HeliosSetup.exe --bundle <payload> <out.exe>`. `build/Build-HeliosPayload.ps1` assembles the payload. It is local to the development VM: the signed driver package comes from Helios `ci\windows\Build-Driver.ps1`, with the helios_umd forwarder + dxvk-helios changes; Mesa, the loaders and CLVK come from the tested bundle. |
| `guest/LookingGlass/` | `idd/` built with `../build-lgidd.ps1` (`x64\Release\LGIdd`), plus the IVSHMEM driver (`ivshmem.inf/.cat/.sys`) from the winboat-org LookingGlass Windows CI package. |
| `guest/LookingGlass/LGIddInstall.exe` | `build/build-lgiddinstall-mingw.sh <this repo> LGIddInstall.exe` (MinGW-w64). It replaces the MSVC build, whose device scan could read past the end of a hardware-ID list and crash before creating the display device. |
| `guest/Fix-HeliosMapCache.ps1` | Plain script, no build. It patches one instruction sequence in the prebuilt `helios_kmd_render.sys` (MAP_BLOB cache mode) and re-signs it with a local test certificate; the source fix is Coletronix/helios `fix/map-blob-host-cache`. A driver package built with that fix makes it a no-op. |
| `guest/flipshim/{x64,x86}/dxgi.dll` | `flipshim-src/` (`build.cmd` x64, `build32.cmd` x86) with MSVC: a proxy dxgi.dll that switches DISCARD swapchains to FLIP_DISCARD. |
