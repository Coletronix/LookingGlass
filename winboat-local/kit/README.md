# WinBoat GPU kit (Helios + Looking Glass)

This adds GPU acceleration to a normal [WinBoat](https://www.winboat.app) install. Windows uses your real
graphics card for Direct3D 11/12, OpenGL and Vulkan. You also get a smooth full Windows desktop in a window
on Linux (Looking Glass). WinBoat keeps working as before: it still manages the VM, and its app windows still work.

It has been used day to day on an NVIDIA RTX 4070, and tested on Intel Arrow Lake integrated graphics.
**AMD GPUs should work but haven't been tested yet.** Please report what happens (see *If something goes wrong*).

## What you need

- WinBoat installed with the **Docker** runtime (not Podman). Its Windows installation must have finished, and
  Windows must have started at least once.
- A GPU on the Linux host:
  - **AMD**: Radeon RX Vega, RX 5000 series or newer, on the normal `amdgpu` driver. Nothing extra to install.
    Older cards are untested.
  - **Intel**: Arc, or integrated graphics from Skylake (6th gen) onward. Integrated graphics works, but it's slow
    for games.
  - **NVIDIA**: the proprietary driver plus the
    [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
    set up for Docker. nouveau isn't supported.
- `python3` and `zstd`. Most distros have them; otherwise install them with your package manager.
- Linux 6.12 or newer is recommended. Older kernels work but keep a source of short (20–40 ms) stutters.
- About 3 GB of free disk space for the host image.

## Install

1. Unpack this folder anywhere, open a terminal in it, and run:

   ```
   ./install.sh
   ```

   It shows the GPU it found and how much video memory Windows gets, and asks for a Windows resolution.
   Your Looking Glass window scales this, so pick your monitor's resolution or something smaller.
   It then asks for your password once (sudo). That sets up a small shared-memory file for Looking Glass
   at every boot.

   It restarts WinBoat's container. Windows shuts down cleanly first.

2. When the terminal says **"Now the Windows part"**, open the Windows desktop from WinBoat. In Windows,
   press **Win+R**, paste the path the terminal printed and press Enter:

   ```
   \\host.lan\Data\winboat-helios-guest\Setup.cmd
   ```

   Click **Yes** on the admin prompt (and **Run** if Windows asks about a file from the network).
   Windows then restarts **twice by itself** and installs the GPU driver and the Looking Glass display.
   This takes about 10 minutes. You don't need to do anything else in Windows.

3. Leave the Linux terminal open. It notices when Windows is done, restarts the container one last time,
   and offers to start Looking Glass. If you closed it, run `./install.sh finish`.

Start Looking Glass any time with `winboat-lg`, or **WinBoat (Looking Glass)** in your app menu.

## Using it

- **Scroll Lock** captures and releases the keyboard and mouse in the Looking Glass window.
- **Looking Glass and WinBoat's app windows don't mix.** WinBoat apps and the WinBoat desktop use Remote Desktop,
  which takes over the Windows session, so Looking Glass shows a frozen or black picture. When you're done with
  WinBoat apps, double-click **Return to Looking Glass** on the Windows desktop (or restart Windows).
- **Games: turn on VSync or cap the frame rate (60 fps works well).** An uncapped game keeps the GPU fully busy.
  Windows' own desktop then stutters, and so does Looking Glass.
- **Older DirectX 11 games** (Unreal Engine 3 era, for example) present frames in an old way that's slow on this
  setup. Copying `guest\flipshim\x64\dxgi.dll` (or `x86` for 32-bit games) next to the game's `.exe` often makes
  them much faster. It logs to `%TEMP%\flipshim.log`; delete the dll to undo.
  **Don't use it with online games that have anti-cheat.** Those usually refuse to run in a VM anyway.
- Edge and Chrome use the GPU for WebGL. WebGPU falls back to software.

## If something goes wrong

- `./install.sh status` shows what's set up.
- Linux side: `docker logs WinBoat`, and stutter logs in `~/.cache/winboat-lg-hitch.log`.
- Windows side:
  - `C:\ProgramData\WinBoatHelios\setup.log`
  - `C:\ProgramData\Helios\logs\`
  - If setup stops, a note appears on the Windows desktop.
- Wrong GPU picked, or the GPU memory amount needs changing:

  ```
  ./install.sh --render-node /dev/dri/renderD129 --vram-gb 4
  ```

  This re-applies the settings; the Windows part doesn't need repeating.
- **Intel integrated graphics: black screen, the display driver restarting over and over, or garbled icons.**
  Newer Intel iGPUs (Meteor Lake, Arrow Lake, Lunar Lake) don't share a cache with the CPU, and the
  prebuilt Helios driver then misses GPU writes. Setup applies a hotfix for this; on an installation made
  with an older kit, run it yourself in Windows (as administrator) and restart Windows:

  ```
  powershell -ExecutionPolicy Bypass -File \\host.lan\Data\winboat-helios-guest\Fix-HeliosMapCache.ps1
  ```

  `-Check` shows whether it is applied, `-Revert` restores the original driver. Also make sure
  `~/.winboat/docker-compose.yml` has `VKR_UMA_SPLIT_HOST_VISIBLE: '1'` and the
  `helios-windows:6.03.8-pinned-r3` image (re-running `./install.sh` sets both).
- **AMD: DirectX 12 apps and games fail to start, or the container log shows
  `vn_encode_VkPhysicalDeviceFragmentShadingRateKHR: Assertion ... failed`.** The AMD Linux driver
  reports variable-rate-shading data in a form the older host image crashed on. Re-run `./install.sh`
  to switch to the `helios-windows:6.03.8-pinned-r3` image, which fixes it.
- **Looking Glass shows nothing and Windows has no "Looking Glass Indirect Display Device".** Older kits
  could fail to install it without saying so (the installer crashed on some machines). In Windows, run
  this as administrator, then start the viewer again:

  ```
  cd "C:\Program Files\Looking Glass (IDD)"
  copy /y \\host.lan\Data\winboat-helios-guest\LookingGlass\LGIddInstall.exe .
  LGIddInstall.exe install
  ```
- AMD/Intel only: if games crash while loading, open `~/.winboat/docker-compose.yml`, change
  `VKR_HIDE_DEVICE_LOCAL_HOST_VISIBLE: '0'` to `'1'`, then run `docker compose up -d` in `~/.winboat`.
- If the Windows desktop goes black or freezes, wait a few seconds; Windows usually recovers by itself.
  If it doesn't, restart the VM from WinBoat.

## Uninstall

1. In Windows, uninstall the GPU driver by running this as administrator:

   ```
   powershell -ExecutionPolicy Bypass -File C:\ProgramData\Helios\Uninstall-Helios.ps1
   ```

2. On Linux, run `./install.sh uninstall`. That restores WinBoat's normal container image and settings, and
   removes the Looking Glass viewer.

## What's inside

| Path | What |
|---|---|
| `install.sh`, `tools/` | Linux installer. `tools/patch_compose.py` edits WinBoat's compose file; PyYAML (MIT) is bundled. |
| `host/helios-windows-…tar.zst` | Docker image: dockur/WinBoat Windows container plus the Helios QEMU and virglrenderer with stutter fixes. |
| `host/looking-glass/` | Looking Glass viewer, built on Debian 12, so it runs on most distros. A few small libraries are bundled in `lib/`. |
| `guest/HeliosSetup.exe` | Helios Windows GPU driver installer (test-signed; it turns on Windows test-signing). |
| `guest/LookingGlass/` | Looking Glass display driver (IDD) and the IVSHMEM driver. |
| `guest/flipshim/` | Optional `dxgi.dll` for older DirectX 11 games. |
| `guest/Fix-HeliosMapCache.ps1` | Hotfix for the Helios driver on Intel iGPUs without a shared CPU/GPU cache (see above). |
| `guest/Setup.cmd`, `Setup.ps1` | Windows setup that does all of the above. |

Sources:
- **Looking Glass and the host image:** <https://github.com/Coletronix/LookingGlass>, branch `helios-local`.
  `winboat-local/` has the image Dockerfile and patches. `./install.sh --build-image` builds the image from
  there instead of using the file.
- **Helios:** <https://github.com/winboat-org>. The driver fix behind `Fix-HeliosMapCache.ps1` is on
  <https://github.com/Coletronix/helios>, branch `fix/map-blob-host-cache`.
