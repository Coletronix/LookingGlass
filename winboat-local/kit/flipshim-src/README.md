# flipshim

flipshim is a proxy `dxgi.dll` that upgrades legacy blt-model D3D10/11 swapchains (`DXGI_SWAP_EFFECT_DISCARD`) to flip model (`FLIP_DISCARD`). Measurements are in FINDINGS F21 and F22.

On Helios, blt presents are serviced by dxgkrnl as a synchronous GDI CPU copy, after the KMD waits on the frame's GPU fence. That costs about 1.3ms per megapixel in the game thread and leaves only 1 frame in flight. Unigine Heaven at 1440p goes from 67 to 159 fps with the shim, and its vsync judder drops from 1.3/s to 0.

## Files (built in the guest)
- 64-bit games: `C:\hb\flipshim\dxgi.dll`
- 32-bit games: `C:\hb\flipshim\x86\dxgi.dll`
- Source: `flipshim.cpp`. Build scripts: `build.cmd` (x64) and `build32.cmd` (x86).

## Use
1. Copy the dll matching the game's bitness next to the game's exe. For Rocket League (64-bit) that is `...\rocketleague\Binaries\Win64\dxgi.dll`.
2. Launch the game once, then read `%TEMP%\flipshim.log`. It should contain `effect=0->4 ... hr=0x00000000`. If it says `not upgraded (MSAA back buffer | sRGB back buffer | ...)`, the shim does nothing for that game.
3. Turn it off without deleting it: create an empty `flipshim.off` next to the dll (or set `FLIPSHIM_DISABLE=1`).
4. Remove it: delete `dxgi.dll` (and `flipshim.off`) from the game folder.

## Notes and caveats
- **Anti-cheat:** a foreign `dxgi.dll` in a game folder is the classic signature of overlays and injectors. Games running Easy Anti-Cheat or BattlEye may refuse to start or flag the account. Only use it where that risk is acceptable (e.g. offline, or when the anti-cheat is disabled).
- **Keep the game capped.** VSync on or a 60fps limit. An uncapped game that saturates the GPU starves dwm and the Looking Glass capture: the game reports 150fps while LG shows about 40fps with constant judder (F22). This happens with or without the shim, but the shim makes an uncapped game much faster, so it hits the limit sooner.
- Left unchanged: SEQUENTIAL swapchains (may rely on preserved back-buffer contents), MSAA back buffers, and sRGB back-buffer formats.
- Exclusive fullscreen still isn't available on the IDD (`DXGI_STATUS_OCCLUDED`), the same as without the shim.
- `FLIPSHIM_FPSCAP=F` (test aid): a Present-time frame limiter for games without their own cap.
- `FLIPSHIM_MAXLATENCY=N` calls `IDXGIDevice1::SetMaximumFrameLatency(N)` on upgraded games. It is optional and off by default.
