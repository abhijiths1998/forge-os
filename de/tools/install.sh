#!/usr/bin/env bash
# Installs a built Hearth (just build) under PREFIX, optionally into a
# DESTDIR (packaging). Adds a login-screen session; changes no default.
#
# Over an older hand-installed ForgeDE, that desktop is left complete as a way
# back: nothing of its old-named files or /usr/lib/forgede is touched, and the
# old command names become links only where nothing is there.
#   tools/install.sh [/usr] [destdir]
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
prefix=${1:-/usr}
dest=${2:-}
r="${dest}${prefix}"
t="${CARGO_TARGET_DIR:-$D/target}/release"

bins=(hearth-comp hearth-daemon hearthctl hearth-portal forge-fetch forge-livewall touchstone)

# An old name as a link to the new one: only where nothing is there, or our
# own link is. Anything else belongs to the older desktop.
compat() { # link, target
    if [[ (! -e $1 && ! -L $1) || (-L $1 && $(readlink "$1") == "$2") ]]; then
        ln -sfn "$2" "$1"
    fi
}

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
# The Flutter bundles keep their lib/ and data/ beside the binary.
for app in shell settings; do
    out="$D/$app/build/linux/x64/release"
    so="$out/bundle/lib/libapp.so"
    # When the last build succeeded: cmake rewrites its manifest every time,
    # while flutter leaves libapp.so's time alone if nothing in it changed.
    built=$so
    [[ $out/install_manifest.txt -nt $built ]] && built=$out/install_manifest.txt
    if [ ! -f "$so" ] || [ -n "$(find "$D/$app/lib" "$D/../apps/forge_ui/lib" "$D/../apps/forge_widget_kit/lib" "$D/../apps/daymark/lib" -name '*.dart' -newer "$built" -print -quit 2>/dev/null)" ]; then
        stale "the $app bundle"
    fi
done

for b in "${bins[@]}"; do
    install -Dm755 "$t/$b" "$r/bin/$b"
done
# Their names before 2.0, for forge.toml commands, keybinds and scripts.
compat "$r/bin/forge-comp" hearth-comp
compat "$r/bin/forge-daemon" hearth-daemon
compat "$r/bin/forge-portal" hearth-portal
compat "$r/bin/forgectl" hearthctl
# forge-fetch's presets and logos (Meniscus shows them in new tabs).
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
# The system sounds (hearth-daemon plays them): whatever is in session/sounds.
for f in "$D"/session/sounds/*.{oga,wav}; do
    [[ ! -f $f ]] || install -Dm644 "$f" "$r/share/forge/sounds/$(basename "$f")"
done
# The app icon set (hearth-daemon reads it), with its credits and licences.
a="$D/crates/forge-app-icons/data"
for f in "$a/app-icons.tsv" "$a/CREDITS.md" "$a"/licenses/*; do
    install -Dm644 "$f" "$r/share/forge/app-icons/${f#"$a/"}"
done
# The default wallpaper, at dawn, by day, at dusk and by night
# (branding-source/wallpapers/still_water.py draws them).
(cd "$D/session/wallpapers" && find . -type f -exec install -Dm644 {} "$r/share/wallpapers/{}" \;)
install -Dm755 "$D/session/hearth-session" "$r/bin/hearth-session"
compat "$r/bin/forgede-session" hearth-session
# An earlier install may have left the KWin session here: without this its
# login-screen entry would stay.
rm -f "$r/bin/forgede-kwin-session" "$r/bin/forge-kwin" \
    "$r/share/wayland-sessions/forgede-kwin.desktop" "$r/share/applications/org.forgeos.kwin.desktop" \
    "$r/lib/qt6/plugins/org.kde.kdecoration3/org.forgeos.decoration.so"
rm -rf "$r/share/plasma/shells/org.forgeos.lockscreen"
# Shares were streamed by xdg-desktop-portal-wlr once; an earlier install left
# it Hearth's setup.
rm -f "$r/lib/systemd/user/xdg-desktop-portal-wlr.service.d/50-hearth.conf" \
    "$r/lib/hearth/xdg/xdg-desktop-portal-wlr/config"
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

install -d "$r/lib/hearth"
install -m755 "$D/session/forge-home-2" "$r/lib/hearth/forge-home-2"
rm -rf "$r/lib/hearth/shell" "$r/lib/hearth/settings"
cp -r "$D/shell/build/linux/x64/release/bundle" "$r/lib/hearth/shell"
cp -r "$D/settings/build/linux/x64/release/bundle" "$r/lib/hearth/settings"
ln -sfn "$prefix/lib/hearth/settings/temper" "$r/bin/temper"
# Its name before 2.0.
compat "$r/bin/forge-de-settings" temper

install -Dm644 "$D/session/hearth.desktop" "$r/share/wayland-sessions/hearth.desktop"
# The entry under the old name is hidden and starts Hearth, for autologin
# files that name it. An older desktop's own entry stays as it is, visible.
e="$r/share/wayland-sessions/forgede.desktop"
if [[ ! -e $e && ! -L $e ]] || grep -qx Exec=hearth-session "$e"; then
    install -Dm644 "$D/session/forgede.desktop" "$e"
fi
for u in "$D"/session/systemd/*.{service,target,timer}; do
    install -Dm644 "$u" "$r/lib/systemd/user/$(basename "$u")"
done
# The wallpaper rotation timer runs for every user (it does nothing until
# wallpapers.toml asks for a rotation).
# pacman's graphical tool has an update notifier of its own: not beside Updates.
install -Dm644 "$D/session/autostart-off/pamac-tray.conf" \
    "$r/lib/systemd/user/app-pamac\\x2dtray@autostart.service.d/50-forge.conf"
install -d "$r/lib/systemd/user/timers.target.wants"
ln -sf ../forge-wallpaper-rotate.timer "$r/lib/systemd/user/timers.target.wants/forge-wallpaper-rotate.timer"
install -Dm644 "$D/session/pam/forge-lock" "${dest}/etc/pam.d/forge-lock"
install -Dm644 "$D/session/udev/70-forge-battery-care.rules" "$r/lib/udev/rules.d/70-forge-battery-care.rules"
install -Dm644 "$D/session/portals/forge.portal" "$r/share/xdg-desktop-portal/portals/forge.portal"
# A shared screen stays what the portal made of it (for every session: there
# is one WirePlumber, and it only ever narrows what a shared screen can see).
install -Dm644 "$D/session/wireplumber/50-forge-screen-share.conf" "$r/share/wireplumber/wireplumber.conf.d/50-forge-screen-share.conf"
install -Dm644 "$D/session/wireplumber/keep-portal-access.lua" "$r/share/wireplumber/scripts/forge/keep-portal-access.lua"
# An older ForgeDE's forge-portals.conf is under share/ and stays its own:
# Hearth's is read from lib/hearth, in a Hearth session only.
install -Dm644 "$D/session/portals/forge-portals.conf" "$r/lib/hearth/xdg/xdg-desktop-portal/forge-portals.conf"
install -d "$r/lib/systemd/user/xdg-desktop-portal.service.d"
cat >"$r/lib/systemd/user/xdg-desktop-portal.service.d/50-hearth.conf" <<CONF
# Hearth sends permission dialogs, screenshots and screen sharing to
# hearth-portal; an older ForgeDE beside it keeps its own setup. This adds
# Hearth's only while Hearth's compositor runs.
[Service]
ExecStartPre=-$prefix/bin/hearth-session portal-env %t/hearth-portal.env
EnvironmentFile=-%t/hearth-portal.env
CONF
# The backend's D-Bus name is shared with that ForgeDE too.
s=org.freedesktop.impl.portal.desktop.forge.service
install -d "$r/share/dbus-1/services"
sed "s#^Exec=.*#Exec=$prefix/bin/hearth-session portal-backend#" "$D/session/portals/$s" >"$r/share/dbus-1/services/$s"
chmod 644 "$r/share/dbus-1/services/$s"
install -d "$r/share/applications"
# Hearth's own two icons; every app's package ships its app's.
mkdir -p "$r/share/icons"
cp -r "$D/session/icons/hicolor" "$r/share/icons/"
cat > "$r/share/applications/org.forgeos.temper.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=Temper
GenericName=Settings
Keywords=settings;preferences;updates;update;displays;screen;appearance;theme;wallpaper;shortcuts;keyboard;mouse;network;wifi;firewall;bluetooth;sound;power;battery;forge settings;forgede settings;hearth settings;
Comment=Displays, look, shortcuts, input, apps, power
Exec=temper
Icon=org.forgeos.temper
Categories=Settings;
OnlyShowIn=Forge;
DESK
install -Dm644 "$D/README.md" "$r/share/doc/hearth/README.md"
rm -rf "$r/share/doc/hearth/adr"
cp -r "$D/docs/adr" "$r/share/doc/hearth/adr"
echo "Hearth installed under $r"
