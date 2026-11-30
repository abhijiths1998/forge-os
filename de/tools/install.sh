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

for b in forge-comp forge-daemon forgectl forge-portal forge-fetch forge-livewall; do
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
# Session helpers: the GPU environment, screen recording, log out.
for f in "$D"/session/bin/*; do
    install -Dm755 "$f" "$r/bin/$(basename "$f")"
done
install -Dm644 "$D/session/data/gamemode.ini" "${dest}/etc/gamemode.ini"

# The Flutter bundles keep their lib/ and data/ beside the binary.
# Refuse a bundle older than its Dart sources (a stale build once hid the
# Power & battery page): run `just build` first.
for app in shell settings; do
    so="$D/$app/build/linux/x64/release/bundle/lib/libapp.so"
    if [ ! -f "$so" ] || [ -n "$(find "$D/$app/lib" "$D/../apps/forge_ui/lib" -name '*.dart' -newer "$so" -print -quit 2>/dev/null)" ]; then
        echo "install.sh: $app bundle is missing or older than its sources; run 'just build' first" >&2
        exit 1
    fi
done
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
