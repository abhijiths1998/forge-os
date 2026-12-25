#!/usr/bin/env bash
# Installs a built ForgeDE (just build) under PREFIX, optionally into a
# DESTDIR (packaging). Adds a login-screen session; changes no default.
#   tools/install.sh [/usr] [destdir]
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
prefix=${1:-/usr}
dest=${2:-}
r="${dest}${prefix}"
t="${CARGO_TARGET_DIR:-$D/target}/release"

bins=(forge-comp forge-daemon forgectl forge-portal forge-fetch forge-livewall forge-kwin)
deco=org.kde.kdecoration3/org.forgeos.decoration.so
deco_so="${FORGE_DECORATION_DIR:-$D/kwin/forge-decoration/build/plugins}/$deco"

# Refuse anything missing or older than its sources (a stale build once hid
# the Power & battery page), before a single file is written: `just build`.
stale() {
    echo "install.sh: $1 is missing or older than its sources; run 'just build' first" >&2
    exit 1
}
for b in "${bins[@]}"; do
    [[ -f $t/$b && -f $t/$b.d ]] || stale "$b"
    # cargo's dep-info names every source the binary was built from.
    while IFS= read -r f; do
        [[ -n $f && $f -nt $t/$b ]] && stale "$b"
    done < <(sed 's/^[^:]*: *//; s/\\ /\x01/g' "$t/$b.d" | tr ' ' '\n' | tr '\001' ' ')
done
if [[ ! -f $deco_so ]] || [[ -n $(find "$D/kwin/forge-decoration" -maxdepth 1 -type f \( -name '*.cpp' -o -name '*.h' -o -name '*.json' \) -newer "$deco_so" -print -quit) ]]; then
    stale "the title bar plugin"
fi
# The Flutter bundles keep their lib/ and data/ beside the binary.
for app in shell settings; do
    so="$D/$app/build/linux/x64/release/bundle/lib/libapp.so"
    if [ ! -f "$so" ] || [ -n "$(find "$D/$app/lib" "$D/../apps/forge_ui/lib" -name '*.dart' -newer "$so" -print -quit 2>/dev/null)" ]; then
        stale "the $app bundle"
    fi
done

for b in "${bins[@]}"; do
    install -Dm755 "$t/$b" "$r/bin/$b"
done
# forge-fetch's presets and logos (Forge Terminal shows them in new tabs).
for f in "$D"/crates/forge-fetch/data/fastfetch/*.jsonc; do
    install -Dm644 "$f" "$r/share/forge/fastfetch/$(basename "$f")"
done
for f in "$D"/crates/forge-fetch/data/logos/*; do
    install -Dm644 "$f" "$r/share/forge/logos/$(basename "$f")"
done
# Live wallpaper shaders (forge-livewall).
for f in "$D"/crates/forge-livewall/shaders/*.frag; do
    install -Dm644 "$f" "$r/share/forge/livewall/$(basename "$f")"
done
install -Dm755 "$D/session/forgede-session" "$r/bin/forgede-session"
# The KWin session and Forge's title bars for it.
install -Dm755 "$D/session/forgede-kwin-session" "$r/bin/forgede-kwin-session"
install -Dm644 "$D/session/forgede-kwin.desktop" "$r/share/wayland-sessions/forgede-kwin.desktop"
install -Dm644 "$D/session/kwin/org.forgeos.kwin.desktop" "$r/share/applications/org.forgeos.kwin.desktop"
install -Dm755 "$deco_so" "$r/lib/qt6/plugins/$deco"
# The lock screen's look, for KWin's screen locker.
for f in metadata.json contents/lockscreen/LockScreen.qml contents/lockscreen/config.xml; do
    install -Dm644 "$D/session/kwin/lockscreen/$f" "$r/share/plasma/shells/org.forgeos.lockscreen/$f"
done
# The theme everywhere. The package build copies it into session/bin (above);
# from the repo it's the ISO's.
if [[ ! -f "$D/session/bin/forge-theme-sync" ]]; then
    install -Dm755 "$D/../profile/airootfs/usr/local/bin/forge-theme-sync" "$r/bin/forge-theme-sync"
fi
# Session helpers: the GPU environment, screen recording, log out.
for f in "$D"/session/bin/*; do
    install -Dm755 "$f" "$r/bin/$(basename "$f")"
done
install -Dm644 "$D/session/data/gamemode.ini" "${dest}/etc/gamemode.ini"

install -d "$r/lib/forgede"
rm -rf "$r/lib/forgede/shell" "$r/lib/forgede/settings"
cp -r "$D/shell/build/linux/x64/release/bundle" "$r/lib/forgede/shell"
cp -r "$D/settings/build/linux/x64/release/bundle" "$r/lib/forgede/settings"
ln -sf "$prefix/lib/forgede/settings/forge-de-settings" "$r/bin/forge-de-settings"

install -Dm644 "$D/session/forgede.desktop" "$r/share/wayland-sessions/forgede.desktop"
for u in "$D"/session/systemd/*; do
    install -Dm644 "$u" "$r/lib/systemd/user/$(basename "$u")"
done
# The wallpaper rotation timer runs for every user (it does nothing until
# wallpapers.toml asks for a rotation).
install -d "$r/lib/systemd/user/timers.target.wants"
ln -sf ../forge-wallpaper-rotate.timer "$r/lib/systemd/user/timers.target.wants/forge-wallpaper-rotate.timer"
install -Dm644 "$D/session/pam/forge-lock" "${dest}/etc/pam.d/forge-lock"
install -Dm644 "$D/session/udev/70-forge-battery-care.rules" "$r/lib/udev/rules.d/70-forge-battery-care.rules"
install -Dm644 "$D/session/portals/forge.portal" "$r/share/xdg-desktop-portal/portals/forge.portal"
install -Dm644 "$D/session/portals/forge-portals.conf" "$r/share/xdg-desktop-portal/forge-portals.conf"
install -Dm644 "$D/session/portals/org.freedesktop.impl.portal.desktop.forge.service" \
    "$r/share/dbus-1/services/org.freedesktop.impl.portal.desktop.forge.service"
install -d "$r/share/applications"
cat > "$r/share/applications/org.forgeos.desktopsettings.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=ForgeDE Settings
Comment=Displays, look, shortcuts, input, apps, power
Exec=forge-de-settings
Icon=preferences-system
Categories=Settings;
OnlyShowIn=Forge;
DESK
install -Dm644 "$D/README.md" "$r/share/doc/forgede/README.md"
cp -r "$D/docs/adr" "$r/share/doc/forgede/adr"
echo "ForgeDE installed under $r"
