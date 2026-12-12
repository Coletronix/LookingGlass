# Looking Glass on WinBoat + Helios (local monitor)

This branch is `winboat-org/LookingGlass` `dx11-legacy`. On Helios, D3D12 tops out at
FL 11_0, so the upstream/master IDD cannot create its D3D12 device. This branch's
IDD falls back to D3D11 staging readback instead. It adds one client fix: damage rects
are clipped to the current frame, which stops a segfault in `rectCopyUnaligned_avx`
after a guest mode change.

## Host

1. Shared memory: `/etc/tmpfiles.d/10-looking-glass.conf`
   `f /dev/shm/looking-glass 0660 <user> <user> -`, then `systemd-tmpfiles --create`.
2. Host stack: build `Dockerfile.helios-pinned` (recommended):
   `docker build -t helios-windows:6.03.8-pinned -f Dockerfile.helios-pinned .`
   It rebuilds venus-protocol fe08e82, virglrenderer 34ef854 (winboat-org fork) and
   qemu-helios 6577af9 from the winboat-devenv pins the guest drivers are built
   against. The stock helios-windows:6.03.8 image ships upstream virglrenderer
   986b5fc + 2 patches and an older qemu-helios. That mismatch produced NVIDIA
   Xid 31/32 PBDMA faults when DWM composed shared surfaces (opening or moving
   windows), then lost devices and a frozen desktop. The fork's "preserve export
   contracts" fix is the prime suspect. The image also enables SPICE (LG input and
   audio) and process render workers, so a hung context gets SIGKILLed instead
   of stalling the render server and QEMU's main loop.
   (`Dockerfile.qemu-spice` is the older variant on top of the stock renderer.)
   QEMU 11.1.1 logs `vhost_set_mem_table failed: Argument list too long` while
   blob memory is mapped. That is harmless for networking; raise
   `vhost max_mem_regions` on the host to silence it.
3. Compose (`~/.winboat/docker-compose.yml`):
   - `image: helios-windows:6.03.8-pinned`
   - `HOST_PORTS: "7149,5930"` keeps the SPICE port on the container instead of
     DNAT'ing it into the VM.
   - Append to `ARGUMENTS`:
     ```
     -object memory-backend-file,id=lgmem,mem-path=/dev/shm/looking-glass,size=128M,share=on
     -device ivshmem-plain,id=lgshm,memdev=lgmem,bus=pcie.0,addr=0x10
     -spice addr=0.0.0.0,port=5930,disable-ticketing=on
     -device virtio-serial-pci,id=lgvser -chardev spicevmc,id=vdagent,name=vdagent
     -device virtserialport,chardev=vdagent,name=com.redhat.spice.0
     -audiodev spice,id=lgaudio -device ich9-intel-hda,id=lgsound -device hda-duplex,audiodev=lgaudio
     ```
   - ports: `127.0.0.1:5930:5930/tcp`
   - volumes: bind `/dev/shm/looking-glass` to the same path.
4. Client: `cmake -G Ninja -DENABLE_X11=OFF -DENABLE_OPENGL=OFF -DENABLE_PULSEAUDIO=OFF client && ninja`,
   then copy `client.ini` to `~/.config/looking-glass/`.

## Guest (elevated)

- `build-lgidd.ps1`: adds the WDK MSBuild integration and Spectre libs to VS Build Tools
  2022, then builds `idd/LGIdd.sln`. It expects Mesa sources at `C:\hb\src\mesa`
  (used only for the Vulkan headers).
- `install-lgidd.ps1`: removes the previous IDD, trusts the build's test-signing cert,
  sets `HKLM\SOFTWARE\LookingGlass\IDD\HeliosRenderAdapter=1` and `D3D11Readback=1` and installs. With the paired renderer, D3D12 FL12_0 device creation succeeds but the device is removed as soon as it opens the IddCx surface, so force the D3D11 path. Set the fixed mode with `ExtraMode="2560x1440@60*"`, then run `pnputil /restart-device` on the IDD.
- `Set-Autologon.ps1 -User <u> -Password <p>`: LGIddHelper needs a console session.

Do not RDP into the VM (for example through WinBoat apps) while you use LG. RDP takes
over the single console session.
