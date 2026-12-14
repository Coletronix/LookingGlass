#!/bin/sh
# Cross-build idd/LGIddInstall/LGIddInstall.exe with MinGW-w64 (no Visual Studio needed).
# usage: build-lgiddinstall-mingw.sh <LookingGlass checkout> <output .exe>
# MinGW's newdev headers/import library lack DiUninstallDriverW and friends, so this
# declares it and links a small import library for newdev.dll generated here.
set -eu
src=$(cd "$1" && pwd); out=$2
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/compat.h" <<'H'
#include <windows.h>
BOOL WINAPI DiUninstallDriverW(HWND hwndParent, LPCWSTR InfPath, DWORD Flags, PBOOL NeedReboot);
H
printf '#include <initguid.h>\n#include <devguid.h>\n' > "$tmp/guids.c"
printf 'LIBRARY newdev.dll\nEXPORTS\nDiInstallDriverW\nDiUninstallDevice\nDiUninstallDriverW\n' > "$tmp/newdev.def"
x86_64-w64-mingw32-dlltool -d "$tmp/newdev.def" -l "$tmp/libnewdev_kit.a"
x86_64-w64-mingw32-gcc -O2 -municode -DUNICODE -D_UNICODE -include "$tmp/compat.h" \
  -o "$out" "$src/idd/LGIddInstall/LGIddInstall.c" "$tmp/guids.c" \
  -L"$tmp" -lnewdev_kit -lsetupapi -lshlwapi -ladvapi32 -static -static-libgcc
x86_64-w64-mingw32-strip "$out"
