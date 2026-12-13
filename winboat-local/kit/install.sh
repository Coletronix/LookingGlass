#!/usr/bin/env bash
# WinBoat Helios kit: GPU acceleration (Helios/Venus) + Looking Glass for an
# existing WinBoat install. Run as your normal user (it asks for sudo once).
#
#   ./install.sh            install, then wait for the Windows side and finish
#   ./install.sh finish     switch to the final display setup and start Looking Glass
#   ./install.sh status     show what is configured
#   ./install.sh uninstall  put WinBoat's container back the way it was
#
# Options for install:
#   --render-node /dev/dri/renderDNNN   GPU to use (default: auto, prefers a discrete GPU)
#   --vram-gb N                         video memory for Windows (default: half the GPU's VRAM, 2-8)
#   --resolution WxH                    Windows resolution in Looking Glass (default: asks, 1920x1080)
#   --build-image                       build the host image from source instead of loading the file
#   --yes                               don't ask for confirmation
set -euo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="helios-windows:6.03.8-pinned-uma"
IMAGE_FILE="$KIT/host/helios-windows-6.03.8-pinned-uma.tar.zst"
FORK_URL="https://github.com/Coletronix/LookingGlass.git"
FORK_REF="helios-local"
WB="${WINBOAT_DIR:-$HOME/.winboat}"
COMPOSE="$WB/docker-compose.yml"
SHM="${WINBOAT_HELIOS_SHM:-/dev/shm/looking-glass}"
TMPFILES="/etc/tmpfiles.d/10-$(basename "$SHM").conf"
APPDIR="$HOME/.local/share/winboat-helios"
GUEST_STAGE="$HOME/winboat-helios-guest"
PATCH=(python3 -I "$KIT/tools/patch_compose.py")

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
YES=0
confirm() {
  [ "$YES" = 1 ] && return 0
  local r; read -r -p "$1 [Y/n] " r || true
  [[ -z "$r" || "$r" =~ ^[Yy] ]]
}
compose() { docker compose --project-directory "$WB" -f "$COMPOSE" "$@"; }
cname() { "${PATCH[@]}" show --compose "$COMPOSE" | python3 -c 'import json,sys;print(json.load(sys.stdin)["container_name"])'; }

# ---------------------------------------------------------------- checks
preflight() {
  bold "Checking this computer"
  command -v python3 >/dev/null || die "python3 is required"
  command -v docker >/dev/null || die "Docker is required (WinBoat's Docker setup)"
  docker info >/dev/null 2>&1 || die "can't talk to Docker as $(id -un). Is the Docker service running and are you in the 'docker' group?"
  docker compose version >/dev/null 2>&1 || die "the Docker Compose plugin is required ('docker compose')"
  [ -e /dev/kvm ] || die "/dev/kvm is missing: enable virtualization (VT-x/AMD-V) in the BIOS"
  [ -f "$COMPOSE" ] || die "no WinBoat install found ($COMPOSE). Install WinBoat and let it finish installing Windows first."
  if [ -f "$WB/winboat.config.json" ] && grep -q '"containerRuntime": *"Podman"' "$WB/winboat.config.json"; then
    die "WinBoat is set to Podman; this kit supports the Docker runtime only"
  fi
  local kv; kv=$(uname -r)
  info "kernel $kv, $(docker --version | sed 's/,.*//')"
  local maj min; maj=${kv%%.*}; min=${kv#*.}; min=${min%%.*}
  if [ "$maj" -lt 6 ] || { [ "$maj" -eq 6 ] && [ "$min" -lt 12 ]; }; then
    warn "kernel older than 6.12: the KVM fix for 20-40ms hitches won't be available (everything else works)"
  fi
}

# ---------------------------------------------------------------- GPU
VENDOR="" RENDER="" VRAM_MIB="" NV_UUID="" NV_CDI=""
detect_gpu() {
  bold "Finding the GPU"
  local best="" bestscore=-1 n dev vendor drv score label
  for n in /sys/class/drm/renderD*; do
    [ -e "$n" ] || continue
    dev=$(readlink -f "$n/device"); vendor=$(cat "$n/device/vendor" 2>/dev/null || echo ?)
    drv=$(basename "$(readlink -f "$n/device/driver" 2>/dev/null)" 2>/dev/null || echo ?)
    case "$vendor" in
      0x1002) label=amd score=3 ;;
      0x10de) label=nvidia score=3 ;;
      0x8086) label=intel score=1
              # Arc cards have their own VRAM; integrated ones don't.
              if [ -d "$dev/tile0/vram0" ] || ls "$dev"/drm/card*/lmem_total_bytes >/dev/null 2>&1; then score=2; fi ;;
      *) label=other score=-1 ;;
    esac
    info "/dev/dri/$(basename "$n"): $label ($drv) $(basename "$dev")"
    if [ -n "$RENDER" ]; then
      [ "/dev/dri/$(basename "$n")" = "$RENDER" ] && { best=$n; VENDOR=$label; }
    elif [ "$score" -gt "$bestscore" ]; then
      best=$n bestscore=$score VENDOR=$label
    fi
  done
  [ -n "$best" ] || die "no usable GPU render node found${RENDER:+ (asked for $RENDER)}"
  RENDER="/dev/dri/$(basename "$best")"
  [ "$VENDOR" = other ] && die "$RENDER is not an AMD, Intel or NVIDIA GPU"
  local drv; drv=$(basename "$(readlink -f "$best/device/driver")")
  [ "$VENDOR" = nvidia ] && [ "$drv" = nouveau ] && die "NVIDIA with nouveau isn't supported; the proprietary driver + NVIDIA Container Toolkit are needed"

  local total_mib=0
  case "$VENDOR" in
    amd) total_mib=$(( $(cat "$best/device/mem_info_vram_total" 2>/dev/null || echo 0) / 1048576 )) ;;
    nvidia)
      command -v nvidia-smi >/dev/null || die "nvidia-smi not found (proprietary NVIDIA driver required)"
      local bus line; bus=$(basename "$(readlink -f "$best/device")")
      line=$(nvidia-smi --query-gpu=pci.bus_id,uuid,memory.total --format=csv,noheader,nounits | awk -F', ' -v b="${bus,,}" 'tolower(substr($1,5))==b || tolower($1)==b')
      [ -n "$line" ] || line=$(nvidia-smi --query-gpu=pci.bus_id,uuid,memory.total --format=csv,noheader,nounits | head -1)
      NV_UUID=$(echo "$line" | awk -F', ' '{print $2}'); total_mib=$(echo "$line" | awk -F', ' '{print $3}')
      if command -v nvidia-ctk >/dev/null && nvidia-ctk cdi list 2>/dev/null | grep "nvidia.com/gpu=$NV_UUID" >/dev/null; then
        NV_CDI="nvidia.com/gpu=$NV_UUID"
      elif docker info 2>/dev/null | grep -i 'Runtimes:.*nvidia' >/dev/null; then
        NV_CDI=""
      else
        die "NVIDIA needs the NVIDIA Container Toolkit set up for Docker (CDI spec or 'nvidia' runtime). See the README."
      fi ;;
    intel) total_mib=0 ;;
  esac
  if [ -z "$VRAM_MIB" ]; then
    if [ "$total_mib" -gt 0 ]; then
      VRAM_MIB=$(( (total_mib / 2 + 512) / 1024 * 1024 ))
      [ "$VRAM_MIB" -lt 2048 ] && VRAM_MIB=2048
      [ "$VRAM_MIB" -gt 8192 ] && VRAM_MIB=8192
    else
      local ram_gib; ram_gib=$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1048576 ))
      VRAM_MIB=$([ "$ram_gib" -ge 16 ] && echo 4096 || echo 2048)
    fi
  fi
  local has=""; [ "$total_mib" -gt 0 ] && has=" (the card has $((total_mib / 1024)) GB)"
  info "using $RENDER ($VENDOR), $((VRAM_MIB / 1024)) GB video memory for Windows$has"
}

# ---------------------------------------------------------------- pieces
setup_shm() {
  if [ -f "$TMPFILES" ] && [ -f "$SHM" ] && [ -O "$SHM" ]; then return; fi
  # test hook: an existing user-owned file without a boot-time rule
  if [ "${WINBOAT_HELIOS_SKIP_TMPFILES:-0}" = 1 ] && [ -O "$SHM" ]; then return; fi
  bold "Looking Glass shared memory"
  info "Looking Glass needs a shared-memory file ($SHM) that exists at every boot."
  info "This writes $TMPFILES and creates the file (needs sudo)."
  confirm "Continue?" || die "cancelled"
  printf 'f %s 0660 %s %s -\n' "$SHM" "$(id -un)" "$(id -gn)" | sudo tee "$TMPFILES" >/dev/null
  sudo systemd-tmpfiles --create "$TMPFILES"
  [ -f "$SHM" ] || die "could not create $SHM"
}

load_image() {
  if docker image inspect "$IMAGE" >/dev/null 2>&1; then info "host image $IMAGE already loaded"; return; fi
  if [ "${BUILD_IMAGE:-0}" = 1 ]; then
    bold "Building the host image from source (20-30 minutes)"
    command -v git >/dev/null || die "git is required for --build-image"
    local src="$APPDIR/src/LookingGlass"
    rm -rf "$src"; git clone --depth 1 --branch "$FORK_REF" "$FORK_URL" "$src"
    docker build -t "$IMAGE" -f "$src/winboat-local/Dockerfile.helios-pinned" "$src/winboat-local"
    return
  fi
  bold "Loading the host image (a minute or two)"
  [ -f "$IMAGE_FILE" ] || die "missing $IMAGE_FILE (or use --build-image)"
  command -v zstd >/dev/null || die "zstd is required to unpack the image (install the 'zstd' package)"
  (cd "$KIT/host" && sha256sum -c --quiet "$(basename "$IMAGE_FILE").sha256") || die "image file is damaged (checksum mismatch); copy it again"
  zstd -dc "$IMAGE_FILE" | docker load
}

pick_spice_port() {
  SPICE_PORT=5930
  local cur; cur=$(grep -oE '127\.0\.0\.1:[0-9]+:5930/tcp' "$COMPOSE" | head -1 | cut -d: -f2 || true)
  if [ -n "$cur" ]; then SPICE_PORT=$cur; return; fi
  while ss -Hltn "sport = :$SPICE_PORT" 2>/dev/null | grep . >/dev/null; do SPICE_PORT=$((SPICE_PORT + 1)); done
}

install_client() {
  bold "Installing the Looking Glass viewer"
  mkdir -p "$APPDIR" "$HOME/.local/bin" "$HOME/.config/looking-glass" "$HOME/.local/share/applications"
  rm -rf "$APPDIR/looking-glass"; cp -r "$KIT/host/looking-glass" "$APPDIR/looking-glass"
  local missing; missing=$(ldd "$APPDIR/looking-glass/looking-glass-client" | awk '/not found/{print $1}' | tr '\n' ' ')
  [ -z "$missing" ] || warn "the viewer needs these libraries; install them with your package manager: $missing"
  local launcher="$HOME/.local/bin/winboat-lg"
  if [ -f "$launcher" ] && ! grep -q winboat-helios "$launcher"; then mv "$launcher" "$launcher.bak"; fi
  cat > "$launcher" <<'EOF'
#!/bin/sh
# Looking Glass viewer for WinBoat + Helios (winboat-helios kit).
# Frame gaps >40ms are logged to ~/.cache/winboat-lg-hitch.log; set LG_HITCH_LOG= to disable.
export LG_HITCH_LOG="${LG_HITCH_LOG-$HOME/.cache/winboat-lg-hitch.log}"
# Phase-locked anti-judder (Wayland only); LG_ANTIJUDDER=0 disables.
export LG_ANTIJUDDER="${LG_ANTIJUDDER-1}"
exec "$HOME/.local/share/winboat-helios/looking-glass/looking-glass-client" "$@"
EOF
  chmod +x "$launcher"
  local ini="$HOME/.config/looking-glass/client.ini"
  if [ -f "$ini" ] && ! grep -q winboat-helios "$ini"; then
    warn "keeping your existing $ini; make sure shmFile=$SHM and [spice] port=$SPICE_PORT"
  else
    sed -e "s/^port=.*/port=$SPICE_PORT/" -e "s|^shmFile=.*|shmFile=$SHM|" "$KIT/host/client.ini" > "$ini"
  fi
  cat > "$HOME/.local/share/applications/winboat-looking-glass.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=WinBoat (Looking Glass)
Comment=Windows desktop with GPU acceleration
Exec=$launcher
Icon=computer
Categories=System;
EOF
  info "start it with: winboat-lg   (or 'WinBoat (Looking Glass)' in your app menu)"
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) warn "$HOME/.local/bin is not on your PATH; run $launcher" ;; esac
}

stage_guest() {
  rm -rf "$GUEST_STAGE"; cp -r "$KIT/guest" "$GUEST_STAGE"
  local creds; creds=$("${PATCH[@]}" show --compose "$COMPOSE" | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["username"] or "");print(d["password"])')
  {
    printf '[display]\r\nResolution=%s\r\n' "$RESOLUTION"
    # WinBoat's Windows account, for automatic sign-in (Looking Glass needs a signed-in session).
    # Setup.cmd deletes the password line from its copy after using it.
    printf '[account]\r\nUsername=%s\r\nPassword=%s\r\n' "$(sed -n 1p <<<"$creds")" "$(sed -n 2p <<<"$creds")"
  } > "$GUEST_STAGE/settings.ini"
  chmod 600 "$GUEST_STAGE/settings.ini"
}

shm_sig() { head -c 4096 "$SHM" 2>/dev/null | sha256sum | cut -c1-16; }

recreate() {
  bold "Restarting the WinBoat container ($1)"
  info "Windows gets a normal shutdown first; this can take up to 2 minutes."
  compose up -d --force-recreate
  local c; c=$(cname)
  for _ in $(seq 60); do [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" = true ] && break; sleep 2; done
  sleep 5
  if docker logs "$c" 2>&1 | grep 'KVM_X86_QUIRK_SLOT_ZAP_ALL disabled' >/dev/null; then info "KVM hitch fix: active"; else info "KVM hitch fix: not available on this kernel"; fi
  if docker logs "$c" 2>&1 | grep -iE 'render device .* unavailable|exit 8[78]' >/dev/null; then
    docker logs --tail 20 "$c"; die "the container could not use $RENDER"
  fi
}

winboat_running() { pgrep -x winboat >/dev/null 2>&1; }

# ---------------------------------------------------------------- commands
cmd_install() {
  preflight
  detect_gpu
  if [ -z "${RESOLUTION:-}" ]; then
    RESOLUTION=1920x1080
    if [ "$YES" != 1 ]; then
      local r; read -r -p "Windows resolution for Looking Glass [1920x1080]: " r || true
      [ -n "$r" ] && RESOLUTION=$r
    fi
  fi
  [[ "$RESOLUTION" =~ ^[0-9]{3,5}x[0-9]{3,5}$ ]] || die "resolution must look like 2560x1440"
  echo
  bold "About to:"
  info "- load the Helios host image ($IMAGE)"
  info "- change $COMPOSE (a backup goes to $WB/backup/)"
  info "- restart the WinBoat container (Windows shuts down cleanly first)"
  info "- install the Looking Glass viewer to $APPDIR"
  confirm "Go ahead?" || die "cancelled"
  if winboat_running; then warn "the WinBoat app is open; please quit it until this finishes"; confirm "Continue anyway?" || die "cancelled"; fi

  local rerun=0
  if "${PATCH[@]}" show --compose "$COMPOSE" | grep '"kit": true, "helios": "Y", "bootstrap": "N"' >/dev/null; then
    rerun=1; info "the kit is already installed; re-applying the settings (the Windows part is not repeated)"
  fi
  setup_shm
  load_image
  pick_spice_port
  mkdir -p "$WB/backup"
  local bak; bak="$WB/backup/$(date +%Y%m%d-%H%M%S)-before-helios-kit-docker-compose.yml"
  cp "$COMPOSE" "$bak"; info "compose backup: $bak"
  "${PATCH[@]}" apply --compose "$COMPOSE" --image "$IMAGE" --vendor "$VENDOR" --render-node "$RENDER" \
    --vram-mib "$VRAM_MIB" --bootstrap "$([ $rerun = 1 ] && echo N || echo Y)" --nvidia-cdi "$NV_CDI" --nvidia-uuid "$NV_UUID" \
    --shm "$SHM" --spice-port "$SPICE_PORT"
  local base; base=$(shm_sig)
  if [ $rerun = 1 ]; then
    recreate "new settings"
    install_client
    stage_guest
    cmd_finish
    return
  fi
  recreate "with Helios, setup mode"
  install_client
  stage_guest

  echo
  bold "Now the Windows part (about 10 minutes, Windows restarts twice by itself):"
  info "1. Open WinBoat and start the Windows desktop (or any Windows app window)."
  info "2. In Windows, press Win+R, paste this and press Enter:"
  echo
  printf '       \\\\host.lan\\Data\\%s\\Setup.cmd\n' "${GUEST_STAGE#"$HOME"/}"
  echo
  info "3. Click 'Yes' on the admin prompt and follow the window."
  echo
  bold "Waiting for Windows to finish (Ctrl+C to stop waiting; then run './install.sh finish' later)..."
  while [ "$(shm_sig)" = "$base" ]; do sleep 10; done
  info "Windows reports the Looking Glass display is up."
  sleep 20
  cmd_finish
}

cmd_finish() {
  [ -f "$COMPOSE" ] || die "no WinBoat compose file at $COMPOSE"
  local st; st=$("${PATCH[@]}" show --compose "$COMPOSE")
  echo "$st" | grep '"kit": true'  >/dev/null|| die "the kit isn't installed yet; run ./install.sh first"
  if echo "$st" | grep '"bootstrap": "Y"' >/dev/null; then
    "${PATCH[@]}" set-bootstrap --compose "$COMPOSE" --value N
    recreate "final display setup"
  fi
  bold "Done."
  info "Looking Glass: run 'winboat-lg'. Scroll Lock captures/releases mouse and keyboard."
  info "Note: opening WinBoat apps (RDP) takes over the Windows session; Looking Glass shows the"
  info "desktop again after you close them and run 'Return to Looking Glass' on the Windows desktop."
  if command -v winboat-lg >/dev/null || [ -x "$HOME/.local/bin/winboat-lg" ]; then
    if [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] && confirm "Start Looking Glass now?"; then
      setsid nohup "$HOME/.local/bin/winboat-lg" >/dev/null 2>&1 < /dev/null &
    fi
  fi
}

cmd_status() {
  [ -f "$COMPOSE" ] || die "no WinBoat compose file at $COMPOSE"
  "${PATCH[@]}" show --compose "$COMPOSE" | python3 -c '
import json,sys; d=json.load(sys.stdin)
for k in ("image","kit","helios","bootstrap","render_node","vram_mib"): print(f"  {k:12} {d[k]}")'
  local c; c=$(cname)
  echo "  container    $(docker inspect -f '{{.State.Status}} (image {{.Config.Image}})' "$c" 2>/dev/null || echo missing)"
  echo "  host image   $(docker image inspect -f '{{.Id}}' "$IMAGE" >/dev/null 2>&1 && echo loaded || echo 'not loaded')"
  echo "  shm          $(ls -l "$SHM" 2>/dev/null || echo missing)"
  echo "  kvm fix      $(docker logs "$c" 2>&1 | grep 'SLOT_ZAP_ALL disabled'  >/dev/null&& echo active || echo 'not active')"
  echo "  viewer       $([ -x "$APPDIR/looking-glass/looking-glass-client" ] && echo installed || echo missing)"
}

cmd_uninstall() {
  [ -f "$COMPOSE" ] || die "no WinBoat compose file at $COMPOSE"
  bold "This puts WinBoat's container back to its normal image and settings."
  info "The Windows drivers stay installed; remove them in Windows with"
  info "  C:\\ProgramData\\Helios\\Uninstall-Helios.ps1   (run as administrator)"
  info "BEFORE this step if you want Windows to go back to its basic display driver."
  confirm "Continue?" || die "cancelled"
  mkdir -p "$WB/backup"
  cp "$COMPOSE" "$WB/backup/$(date +%Y%m%d-%H%M%S)-before-helios-kit-uninstall-docker-compose.yml"
  local old; old=$("${PATCH[@]}" remove --compose "$COMPOSE" --shm "$SHM")
  info "image back to $old"
  compose up -d --force-recreate
  rm -rf "$APPDIR/looking-glass" "$GUEST_STAGE"
  rm -f "$HOME/.local/share/applications/winboat-looking-glass.desktop"
  if grep -q winboat-helios "$HOME/.local/bin/winboat-lg" 2>/dev/null; then rm -f "$HOME/.local/bin/winboat-lg"; fi
  info "Left in place: $SHM setup ($TMPFILES) and the Docker image"
  info "($IMAGE; remove with 'docker image rm $IMAGE')."
}

CMD=install BUILD_IMAGE=0 RESOLUTION=""
while [ $# -gt 0 ]; do
  case "$1" in
    install|finish|status|uninstall) CMD=$1 ;;
    --render-node) RENDER=$2; shift ;;
    --vram-gb) VRAM_MIB=$(( $2 * 1024 )); shift ;;
    --resolution) RESOLUTION=$2; shift ;;
    --build-image) BUILD_IMAGE=1 ;;
    --yes|-y) YES=1 ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1 (see --help)" ;;
  esac
  shift
done
"cmd_$CMD"
