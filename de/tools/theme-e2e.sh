#!/usr/bin/env bash
# The live theme test (crates/forge-kwin/tests/theme.sh) in a private nested
# KWin session with its own HOME. Build first: just build, plus forge-terminal
# (apps/forge-terminal, meson).
#   KWIN_ROOT=… TERMINAL_APP=…/forge-terminal tools/theme-e2e.sh
#   FORGE_SHOTS   where the screenshots go (default: the work folder)
set -eu
D=$(cd "$(dirname "$0")/.." && pwd)
W=${FORGE_NESTED_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/forge-theme.XXXXXX")}
# Without it KWin quietly draws Breeze and the colour checks fail confusingly.
deco=org.kde.kdecoration3/org.forgeos.decoration.so
if [[ ! -f ${FORGE_DECORATION_DIR:-$D/kwin/forge-decoration/build/plugins}/$deco && ! -f /usr/lib/qt6/plugins/$deco ]]; then
    echo "theme-e2e.sh: Forge's title bar plugin isn't built: run 'just decoration' or set FORGE_DECORATION_DIR" >&2
    exit 2
fi
mkdir -p "$W/home" "$W/bin"

# The login screen is root's: nothing here may reach polkit or the system bus.
printf '#!/bin/sh\nexit 126\n' >"$W/bin/pkexec"
chmod +x "$W/bin/pkexec"

if [[ -z ${QT_PROBE:-} ]]; then
    QT_PROBE=$W/bin/qt_probe
    # shellcheck disable=SC2046
    g++ -O1 -fPIC "$D/crates/forge-kwin/tests/theme/qt_probe.cpp" -o "$QT_PROBE" $(pkg-config --cflags --libs Qt6Widgets)
fi

export FORGE_NESTED_DIR=$W HOME=$W/home PATH="$W/bin:$PATH" QT_PROBE
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent
# The repo's copy, executable as it is once installed.
install -m755 "$D/../profile/airootfs/usr/local/bin/forge-theme-sync" "$W/bin/forge-theme-sync"
export FORGE_THEME_SYNC=$W/bin/forge-theme-sync
export TERMINAL_APP=${TERMINAL_APP:?the built forge-terminal}
export FORGE_NESTED_TIMEOUT=${FORGE_NESTED_TIMEOUT:-120}
unset GSETTINGS_BACKEND
# Document portal mounts a folder in the private runtime dir: take it down.
trap 'fusermount3 -uz "$W/run/doc" 2>/dev/null || true' EXIT
"$D/tools/nested-kwin.sh" --shell "$D/crates/forge-kwin/tests/theme.sh"
