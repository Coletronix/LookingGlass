# Looking Glass on WinBoat + Helios (local monitor)

This branch is `winboat-org/LookingGlass` `dx11-legacy`. On Helios, D3D12 tops out at
FL 11_0, so the upstream/master IDD cannot create its D3D12 device. This branch's
IDD falls back to D3D11 staging readback instead. It adds one client fix: damage rects
are clipped to the current frame, which stops a segfault in `rectCopyUnaligned_avx`
after a guest mode change.

## Host

1. Shared memory: `/etc/tmpfiles.d/10-looking-glass.conf`
   `f /dev/shm/looking-glass 0660 <user> <user> -`, then `systemd-tmpfiles --create`.
2. QEMU with SPICE: the stock `helios-windows` QEMU is built `--disable-spice`. SPICE
   carries LG input, audio and clipboard.
   The same image also rebuilds virglrenderer with `-Drender-server-worker=process`.
   In the stock thread mode, a context stuck in NVIDIA's `vkDestroyDevice` after a GPU
   fault (Xid 31) blocks the render server and QEMU's main loop, which freezes the whole
   VM. Process workers get SIGKILLed instead. The 4 GiB VRAM budget then applies per
   context.
   `docker build -t helios-windows:6.03.8-spice-proc -f Dockerfile.qemu-spice .`
   (run from this directory; `patches/` are copied from winboat-org/helios-windows)
3. Compose (`~/.winboat/docker-compose.yml`):
   - `image: helios-windows:6.03.8-spice-proc`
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
  sets `HKLM\SOFTWARE\LookingGlass\IDD\HeliosRenderAdapter=1` and installs.
- `Set-Autologon.ps1 -User <u> -Password <p>`: LGIddHelper needs a console session.

Do not RDP into the VM (for example through WinBoat apps) while you use LG. RDP takes
over the single console session.
