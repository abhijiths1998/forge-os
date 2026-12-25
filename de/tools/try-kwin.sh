#!/usr/bin/env bash
# Puts "ForgeDE (KWin)" on this computer to try, next to the ForgeDE session.
#   tools/try-kwin.sh          packages, build, backup, install (asks for sudo)
#   tools/try-kwin.sh undo     puts every Forge file back as it was
# Run it as yourself, not with sudo. The KDE packages stay after undo.
set -eEuo pipefail
trap 'echo "try-kwin.sh: stopped at line $LINENO, nothing after it was done" >&2' ERR
D=$(cd "$(dirname "$0")/.." && pwd)
R=$(cd "$D/.." && pwd)
root=${FORGE_TRY_ROOT:-}   # tests only: a pretend / (no sudo, no pacman, no build)
home=${FORGE_TRY_HOME:-$HOME}
save="$home/.local/state/forge/backups/before-kwin"
as_root() { if [[ -n $root ]]; then "$@"; else sudo "$@"; fi; }
[[ $EUID -ne 0 || -n $root ]] || { echo "run it without sudo" >&2; exit 1; }

# Everything the install writes that isn't Forge-only by folder.
list_files() {
    (cd "${root:-/}" && find usr/bin usr/local/bin usr/lib/forgede usr/lib/systemd/user usr/share/forge \
        usr/share/doc/forgede usr/share/plasma/shells usr/share/wayland-sessions usr/share/applications \
        usr/lib/qt6/plugins/org.kde.kdecoration3 usr/share/xdg-desktop-portal usr/share/dbus-1/services \
        usr/lib/udev/rules.d etc/pam.d etc/gamemode.ini \
        \( -type f -o -type l \) 2>/dev/null || true) | grep -iE 'forge|etc/gamemode\.ini' | LC_ALL=C sort
}

if [[ ${1:-} == undo ]]; then
    [[ -f $save/files.tar && -f $save/files.txt ]] || { echo "no backup in $save" >&2; exit 1; }
    # Only what the install added: what's there now and wasn't before.
    if [[ -f $save/added.txt ]]; then
        while IFS= read -r f; do as_root rm -f -- "$root/$f"; done <"$save/added.txt"
    fi
    as_root tar -C "${root:-/}" -xpf "$save/files.tar"
    for f in forge forge-theme-sync; do
        [[ -f $save/local-$f ]] && cp -p "$save/local-$f" "$home/.local/bin/$f"
    done
    [[ -f $save/local-forge-browser ]] && cp -p --remove-destination "$save/local-forge-browser" "$home/.local/bin/forge-browser"
    [[ -f $save/local-forge-terminal ]] && cp -p --remove-destination "$save/local-forge-terminal" "$home/.local/lib/forge-terminal/bin/forge-terminal"
    [[ -n $root ]] || systemctl --user daemon-reload
    echo "Forge is back as it was. Log out and choose ForgeDE."
    exit 0
fi

if [[ -z $root ]]; then
    # Without -y: the versions that match the Qt already installed.
    sudo pacman -S --needed kwin qt6ct adw-gtk-theme cliphist wl-clip-persist udiskie
    (cd "$D" && cargo build --release)
    for app in shell settings; do (cd "$D/$app" && flutter build linux --release); done
    cmake -S "$D/kwin/forge-decoration" -B "$D/kwin/forge-decoration/build" -G Ninja -DCMAKE_BUILD_TYPE=Release
    cmake --build "$D/kwin/forge-decoration/build"
    # The two apps this changes that live in ~/.local.
    cmake -S "$R/apps/forge-browser" -B "$R/apps/forge-browser/build" -G Ninja -DCMAKE_BUILD_TYPE=Release
    cmake --build "$R/apps/forge-browser/build" --target forge-browser
    [[ -d $R/apps/forge-terminal/build ]] || meson setup "$R/apps/forge-terminal/build" "$R/apps/forge-terminal" --buildtype=release
    ninja -C "$R/apps/forge-terminal/build" forge-terminal
fi
browser=${FORGE_TRY_BROWSER:-$R/apps/forge-browser/build/forge-browser}
terminal=${FORGE_TRY_TERMINAL:-$R/apps/forge-terminal/build/forge-terminal}

# The backup is made once, so a second run can't replace it with the new files.
if [[ ! -f $save/files.tar ]]; then
    mkdir -p "$save"
    list_files >"$save/files.txt"
    tar -C "${root:-/}" -cpf "$save/files.tar.part" -T "$save/files.txt"
    for f in forge forge-theme-sync; do
        [[ -f $home/.local/bin/$f ]] && cp -p "$home/.local/bin/$f" "$save/local-$f"
    done
    cp -p "$home/.local/bin/forge-browser" "$save/local-forge-browser" 2>/dev/null || true
    cp -p "$home/.local/lib/forge-terminal/bin/forge-terminal" "$save/local-forge-terminal" 2>/dev/null || true
    mv "$save/files.tar.part" "$save/files.tar"
fi

as_root "$D/tools/install.sh" /usr ${root:+"$root"}
for f in forge forge-theme-sync; do
    as_root install -Dm755 "$R/profile/airootfs/usr/local/bin/$f" "$root/usr/local/bin/$f"
    # October's copies here won over the current ones: themes went out wrong.
    # They're in the backup.
    [[ -f $save/local-$f ]] && rm -f "$home/.local/bin/$f"
done
# Only where a copy already was; --remove-destination: they may be running.
[[ -f $save/local-forge-browser ]] && cp --remove-destination "$browser" "$home/.local/bin/forge-browser"
[[ -f $save/local-forge-terminal ]] && cp --remove-destination "$terminal" "$home/.local/lib/forge-terminal/bin/forge-terminal"
list_files | LC_ALL=C comm -13 "$save/files.txt" - >"$save/added.txt"
[[ -n $root ]] || systemctl --user daemon-reload
echo
echo "Installed. Log out, and at the login screen choose \"ForgeDE (KWin)\"."
echo "Something wrong? Log out and choose ForgeDE, or: $D/tools/try-kwin.sh undo"
