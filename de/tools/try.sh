#!/usr/bin/env bash
# Forge OS 2.0 in a window on your current desktop, to click around in.
#
#   tools/try.sh             start it (takes a copy of the built apps the first time)
#   tools/try.sh --refresh   take a fresh copy of the built apps first
#   tools/try.sh --reset     forget what was done in the trial, then start
#
# Close the window to end it. It runs in a box: a home folder of its own
# (target/try/home), the system read-only, your files, drives, D-Bus, sound,
# keyring and disks out of reach, and no way to become root. So Wi-Fi, sound,
# installing programs and passwords don't work in it.
set -eu
D=$(cd "$(dirname "$0")/.." && pwd)
R=$(cd "$D/.." && pwd)
T="$D/target/try"
A="$T/apps"
say() { printf '%s\n' "$*"; }
die() { say "try.sh: $*" >&2; exit 1; }

refresh=0
for a in "$@"; do
    case $a in
    --refresh) refresh=1 ;;
    --reset) rm -rf "$T/home" ;;
    *) sed -n '2,/^set -eu/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    esac
done
[[ -n ${WAYLAND_DISPLAY:-} ]] || die "start it from a terminal on your desktop"
for c in bwrap jq dbus-daemon; do command -v "$c" >/dev/null || die "$c is not installed"; done

# A copy, so that a build running meanwhile can't change a program in use.
snapshot() {
    local n="$T/apps.new" b name dir f
    say "Copying the built apps…"
    rm -rf "$n"
    mkdir -p "$n"/{bin,lib,share/applications,share/icons,share/covers}
    for f in hearth-comp hearth-daemon hearthctl; do
        [[ -x $D/target/release/$f ]] || die "$f is not built"
        cp --reflink=auto "$D/target/release/$f" "$n/bin/"
    done
    add() { # name, bundle
        [[ -d $2 ]] || { say "  not built yet: $1"; return 0; }
        cp -r --reflink=auto "$2" "$n/lib/$1"
        # The app's own background program and data, beside it as when installed.
        for f in "$R/apps/$1"/build/cargo/release/* "$R/apps/$1/build/$1"-{cli,daemon}; do
            [[ -f $f && -x $f && $f != *.so ]] && cp --reflink=auto "$f" "$n/lib/$1/"
        done
        for f in "$R/apps/$1"/data/{sets,templates,tools.toml,moulds,features}; do
            [[ -e $f ]] && cp -r "$f" "$n/lib/$1/data/"
        done
        for f in "$n/lib/$1"/*; do
            [[ -f $f && -x $f ]] && ln -sf "../lib/$1/${f##*/}" "$n/bin/${f##*/}"
        done
        return 0
    }
    add hearth-shell "$D/shell/build/linux/x64/release/bundle"
    add temper "$D/settings/build/linux/x64/release/bundle"
    # Not the system setup: it belongs on an empty computer.
    for dir in "$R"/apps/*/; do
        name=$(basename "$dir")
        [[ -f $dir/pubspec.yaml && -d $dir/linux && $name != crucible ]] || continue
        add "$name" "${dir}build/linux/x64/release/bundle"
        [[ -d $n/lib/$name ]] || continue
        for f in "$dir"data/*.desktop; do [[ $f == *autostart* || ! -f $f ]] || cp "$f" "$n/share/applications/"; done
        [[ ! -d ${dir}data/icons ]] || cp -r "${dir}data/icons/." "$n/share/icons/"
    done
    if [[ -x $R/apps/prospector/build/prospector ]]; then
        cp "$R/apps/prospector/build/prospector" "$n/bin/"
        cp "$R/apps/prospector/data/org.forgeos.prospector.desktop" "$n/share/applications/"
        [[ ! -d $R/apps/prospector/data/icons ]] || cp -r "$R/apps/prospector/data/icons/." "$n/share/icons/"
    fi
    printf '[Desktop Entry]\nType=Application\nName=Temper\nComment=Settings\nExec=temper\nIcon=org.forgeos.temper\nCategories=Settings;\n' \
        >"$n/share/applications/org.forgeos.temper.desktop"
    cp -r "$D/session/icons/." "$n/share/icons/"
    cp -r --reflink=auto "$D/session/wallpapers" "$n/share/wallpapers"
    for dir in "$R"/games/*/ "$R"/games/vintage/*/; do
        name=$(basename "$dir")
        [[ -x $dir$name && -f $dir$name.desktop.in ]] || continue
        cp "$dir$name" "$n/bin/"
        [[ ! -d ${dir}icons ]] || cp -r "${dir}icons/." "$n/share/icons/"
    done
    # Covers are made when forge-games is packaged; without them the names show.
    for f in "${FORGE_COVERS:-$D/target/try/covers}"/*.png; do [[ ! -f $f ]] || cp "$f" "$n/share/covers/"; done
    jq --arg b "$A/bin" --arg c "$A/share/covers" '[.[] | select(.package == null)
        | .exec = $b + "/" + (.exec | split("/") | last) | .cover = $c + "/" + (.cover | split("/") | last)]' \
        "$R/packages/forge-games/games.json" >"$n/share/games.json"
    rm -rf "$A"
    mv "$n" "$A"
}
((refresh)) || [[ ! -d $A ]] && snapshot

H="$T/home"
mkdir -p "$H"/{.config/forge,.local/share,.local/state,.cache,Documents,Pictures,Downloads}
W=$(mktemp -d "$T/run.XXXXXX")
trap 'rm -rf "$W"' EXIT
[[ -f $H/.config/forge/forge.toml ]] || "$A/bin/hearthctl" config defaults >"$H/.config/forge/forge.toml"
# Nothing may ask for a password or put this computer to sleep.
sed -i 's/^\(lock_after_secs\|screen_off_after_secs\|suspend_after_secs\) *=.*/\1 = 0/; s/^lock_on_suspend *=.*/lock_on_suspend = false/' "$H/.config/forge/forge.toml"
[[ -f $H/.config/forge/theme.json ]] || cp "$HOME/.config/forge/theme.json" "$H/.config/forge/" 2>/dev/null || true

cat >"$W/dbus.conf" <<'X'
<busconfig><type>session</type><listen>unix:path=/run/trial/bus</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
X
cat >"$W/inside.sh" <<'X'
#!/usr/bin/env bash
# In the box: the session bus, then Hearth, its daemon and its shell.
cd "$HOME"
wait_for() { for _ in $(seq 150); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done; return 1; }
L=$XDG_RUNTIME_DIR
dbus-daemon --nofork --config-file=/run/trial-setup/dbus.conf >"$L/dbus.log" 2>&1 &
wait_for test -S "$L/bus"
WAYLAND_DISPLAY=/run/host-wayland hearth-comp --nested >"$HOME/hearth.log" 2>&1 &
comp=$!
wait_for grep -q 'Hearth on ' "$HOME/hearth.log" || { cat "$HOME/hearth.log" >&2; exit 1; }
export WAYLAND_DISPLAY=$(sed -n 's/.*Hearth on \([^ ]*\) (IPC .*/\1/p' "$HOME/hearth.log" | head -1)
export FORGE_SOCK=$(sed -n 's/.*Hearth on [^ ]* (IPC \([^)]*\)).*/\1/p' "$HOME/hearth.log" | head -1)
export FORGE_DAEMON_SOCK=$L/daemon.sock GDK_BACKEND=wayland
hearth-daemon --no-forged-compat --no-power-policy >"$HOME/daemon.log" 2>&1 &
wait_for test -S "$FORGE_DAEMON_SOCK"
hearth-shell >"$HOME/shell.log" 2>&1 &
echo "Forge OS 2.0 is running. Close its window to end it."
if [[ -n ${TRY_HOOK:-} ]]; then bash -c "$TRY_HOOK"; kill "$comp"; fi
wait "$comp"
X

host=$WAYLAND_DISPLAY
[[ $host == /* ]] || host="$XDG_RUNTIME_DIR/$host"
box=(--unshare-pid --unshare-ipc --die-with-parent --ro-bind / / --proc /proc --dev /dev --tmpfs /dev/shm --tmpfs /tmp --tmpfs /run --tmpfs /home --tmpfs /root)
for p in /mnt /media /srv; do [[ -d $p ]] && box+=(--tmpfs "$p"); done
for p in /dev/dri /dev/nvidia* /dev/input; do [[ -e $p ]] && box+=(--dev-bind "$p" "$p"); done
for p in /run/udev /run/systemd/resolve; do [[ -e $p ]] && box+=(--ro-bind "$p" "$p"); done
box+=(--ro-bind "$A" "$A" --bind "$H" "$H" --ro-bind "$W" /run/trial-setup --ro-bind "$host" /run/host-wayland --dir /run/trial --chmod 0700 /run/trial)
vars=("PATH=$A/bin:/usr/bin" "HOME=$H" "USER=$USER" "LANG=${LANG:-C.UTF-8}" SHELL=/bin/bash XDG_RUNTIME_DIR=/run/trial
    "XDG_DATA_DIRS=$A/share:/usr/share" DBUS_SESSION_BUS_ADDRESS=unix:path=/run/trial/bus DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/none
    "FORGE_CONFIG=$H/.config/forge/forge.toml" "FORGE_SYSTEM_WALLPAPERS=$A/share/wallpapers" "FORGE_GAMES_JSON=$A/share/games.json"
    XDG_CURRENT_DESKTOP=Forge XDG_SESSION_TYPE=wayland GSETTINGS_BACKEND=memory SDL_AUDIODRIVER=dummy)
for v in TZ GBM_BACKEND __GLX_VENDOR_LIBRARY_NAME TRY_HOOK FORGE_TEST_INPUT; do [[ -z ${!v:-} ]] || vars+=("$v=${!v}"); done
limit=()
[[ -n ${FORGE_SANDBOX:-} ]] || limit=(systemd-run --user --scope -q -p MemoryMax=5G)
"${limit[@]}" bwrap "${box[@]}" env -i "${vars[@]}" bash /run/trial-setup/inside.sh
