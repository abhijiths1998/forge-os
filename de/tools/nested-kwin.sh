#!/usr/bin/env bash
# ForgeDE on KWin, nested for development: a private D-Bus session, runtime
# dir and config, so nothing of the running desktop is touched.
#
#   tools/nested-kwin.sh [--windowed] [--shell] [--lockscreen] [command [args…]]
#
# With a command, it runs inside (FORGE_SOCK set) and everything stops when it
# ends; without one, it runs until Ctrl+C.
#   KWIN_ROOT          an unpacked KWin (usr/bin, usr/lib, usr/share), if it
#                      isn't installed
#   FORGE_NESTED_DIR   work folder (default: a new one in $TMPDIR)
#   FORGE_CONFIG       a forge.toml to start from
#   FORGE_NESTED_TIMEOUT  stop after this many seconds
#   FORGE_NESTED_OUTPUTS  how many virtual screens (default 1)
#   --lockscreen       KWin's screen locker with Forge's theme; its password
#                      is "forge-test", never a real one (PAM is redirected)
#   FORGE_DECORATION_DIR   the built title bar plugin's "plugins" folder
# Build first: cargo build --release -p forge-kwin -p forgectl (-p forge-daemon,
# -p forge-livewall and the Flutter shell for --shell; just decoration for
# Forge's title bars).
set -eu
D=$(cd "$(dirname "$0")/.." && pwd)
T="${CARGO_TARGET_DIR:-$D/target}/release"
mode=--virtual
shell=
lockscreen=
while [[ ${1:-} == --* ]]; do
    case $1 in
        --windowed) mode=--windowed ;;
        --virtual) mode=--virtual ;;
        --shell) shell=1 ;;
        --lockscreen) lockscreen=1 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

W=${FORGE_NESTED_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/forge-kwin.XXXXXX")}
export FORGE_NESTED_DIR="$W"
mkdir -p "$W"/{run,config/forge,config/kwin,data/applications,cache,state}
chmod 700 "$W/run"
rm -f "$W"/run/wayland-* "$W"/run/forge*.sock "$W/run/forge-kwin.locked" "$W/env"

theme="${XDG_CONFIG_HOME:-$HOME/.config}/forge/theme.json"
[[ -f $theme ]] && cp "$theme" "$W/config/forge/theme.json"
if [[ -n ${FORGE_CONFIG:-} ]]; then cp "$FORGE_CONFIG" "$W/config/forge/forge.toml"; fi
unset FORGE_CONFIG

host_wayland=${WAYLAND_DISPLAY:-wayland-0}
[[ $host_wayland == /* ]] || host_wayland="${XDG_RUNTIME_DIR:-}/$host_wayland"
kwin_args=(--no-kactivities --xwayland)
[[ -n $lockscreen ]] || kwin_args+=(--no-lockscreen)
if [[ $mode == --virtual ]]; then
    kwin_args+=(--virtual --width 1600 --height 900 ${FORGE_NESTED_OUTPUTS:+--output-count $FORGE_NESTED_OUTPUTS})
else
    kwin_args+=(--wayland-display "$host_wayland" --width 1600 --height 900)
fi

export XDG_RUNTIME_DIR="$W/run" XDG_CONFIG_HOME="$W/config" XDG_DATA_HOME="$W/data"
export XDG_CACHE_HOME="$W/cache" XDG_STATE_HOME="$W/state"
export XDG_CURRENT_DESKTOP=Forge XDG_SESSION_TYPE=wayland
export FORGE_SOCK="$W/run/forge.sock" FORGE_DAEMON_SOCK="$W/run/daemon.sock"
export FORGE_KWIN_CONFIG="$W/config/kwin"
unset WAYLAND_DISPLAY DISPLAY XAUTHORITY HYPRLAND_INSTANCE_SIGNATURE

# Forge's title bars, if built.
deco=${FORGE_DECORATION_DIR:-$D/kwin/forge-decoration/build/plugins}
[[ -d $deco ]] && export FORGE_QT_PLUGIN_DIRS="$deco"

# KWin only lets a program with this take screenshots.
sed "s|^Exec=.*|Exec=$T/forge-kwin|" "$D/session/kwin/org.forgeos.kwin.desktop" >"$W/data/applications/org.forgeos.kwin.desktop"
"$T/forge-kwin" --write-config "$FORGE_KWIN_CONFIG"

# What only KWin (and its wrapper) get when it's an unpacked copy.
kwin_env=(XDG_CONFIG_HOME="$FORGE_KWIN_CONFIG")
if [[ -n ${KWIN_ROOT:-} ]]; then
    r=$KWIN_ROOT/usr
    kwin_env+=(
        LD_LIBRARY_PATH="$r/lib"
        QT_PLUGIN_PATH="$r/lib/qt6/plugins:/usr/lib/qt6/plugins"
        QML2_IMPORT_PATH="$r/lib/qt6/qml:/usr/lib/qt6/qml"
        XDG_DATA_DIRS="$r/share:/usr/share"
    )
fi
if [[ -d $deco ]]; then
    kwin_env+=(QT_PLUGIN_PATH="$deco:${KWIN_ROOT:+$KWIN_ROOT/usr/lib/qt6/plugins:}/usr/lib/qt6/plugins")
fi

if [[ -n $lockscreen ]]; then
    mkdir -p "$W/pam" "$W/data/plasma/shells"
    rm -rf "$W/data/plasma/shells/org.forgeos.lockscreen"
    cp -r "$D/session/kwin/lockscreen" "$W/data/plasma/shells/org.forgeos.lockscreen"
    cc -shared -fPIC -O1 "$D/crates/forge-kwin/tests/lock/pam_shim.c" -o "$W/pam/shim.so" -lpam
    printf '#!/bin/sh\n[ "$(tr -d "\\0")" = forge-test ]\n' >"$W/pam/check"
    chmod +x "$W/pam/check"
    printf 'auth required pam_exec.so expose_authtok quiet %s\naccount required pam_permit.so\n' "$W/pam/check" >"$W/pam/kde"
    printf 'auth required pam_deny.so\naccount required pam_deny.so\n' >"$W/pam/other"
    kwin_env+=(LD_PRELOAD="$W/pam/shim.so" FORGE_TEST_PAM_DIR="$W/pam" QML_XHR_ALLOW_FILE_READ=1)
fi
# The bridge runs kscreen-doctor, which an unpacked KWin brings along.
if [[ -n ${KWIN_ROOT:-} ]]; then
    mkdir -p "$W/bin"
    printf '#!/bin/sh\nLD_LIBRARY_PATH=%s QT_PLUGIN_PATH=%s:/usr/lib/qt6/plugins exec %s "$@"\n' \
        "$KWIN_ROOT/usr/lib" "$KWIN_ROOT/usr/lib/qt6/plugins" "$KWIN_ROOT/usr/bin/kscreen-doctor" >"$W/bin/kscreen-doctor"
    chmod +x "$W/bin/kscreen-doctor"
    export PATH="$PATH:$W/bin"
fi

# The bridge's idle timers are real: a nested session must not put the
# machine to sleep. (Tests bring their own stub, further up the PATH.)
if [[ $(command -v systemctl) == /usr/* || $(command -v systemctl) == /bin/* ]]; then
    mkdir -p "$W/guard"
    printf '#!/bin/sh\ncase "$*" in *suspend*|*hibernate*|*poweroff*|*reboot*) echo "nested: not running systemctl $*" >&2; exit 0 ;; esac\nexec %s "$@"\n' \
        "$(command -v systemctl)" >"$W/guard/systemctl"
    chmod +x "$W/guard/systemctl"
    export PATH="$W/guard:$PATH"
fi

# As the session does: the wrapper finds Forge's kwin_wayland launcher first.
kwin_path=$PATH
[[ -z ${KWIN_ROOT:-} ]] || kwin_path=$KWIN_ROOT/usr/bin:$PATH
if [[ -n $lockscreen ]]; then
    # The packaged KWin has a file capability, so the loader drops LD_PRELOAD
    # for it and its greeter: passwords would go to the real PAM and lock the
    # user's account (faillock; it happened on 25 Dec 2026). A copy has none.
    mkdir -p "$W/plain"
    cp --no-preserve=all "$(PATH=$kwin_path command -v kwin_wayland)" "$W/plain/kwin_wayland"
    chmod 755 "$W/plain/kwin_wayland"
    kwin_path=$W/plain:$kwin_path
fi
kwin_env+=(PATH="$FORGE_KWIN_CONFIG/bin:$kwin_path")

# KWin runs this once it's up (and again after a restart).
cat >"$W/startup" <<EOF
#!/bin/sh
printf 'export WAYLAND_DISPLAY=%s DISPLAY=%s XAUTHORITY=%s\n' "\$WAYLAND_DISPLAY" "\$DISPLAY" "\$XAUTHORITY" >"$W/env.tmp"
mv "$W/env.tmp" "$W/env"
EOF
chmod +x "$W/startup"

cleanup() {
    # Everything started here, and nothing else, has this runtime dir.
    local p pids=()
    for p in /proc/[0-9]*; do
        [[ ${p#/proc/} != "$$" && ${p#/proc/} != "$BASHPID" ]] || continue
        { tr '\0' '\n' <"$p/environ" | grep -qx "XDG_RUNTIME_DIR=$W/run"; } 2>/dev/null && pids+=("${p#/proc/}")
    done
    ((${#pids[@]})) || return 0
    kill "${pids[@]}" 2>/dev/null || true
    sleep 0.3
    kill -9 "${pids[@]}" 2>/dev/null || true
}
trap cleanup EXIT

inner=$(cat <<'EOF'
set -eu
W=$1; T=$2; D=$3; shell=$4; shift 4
declare -a kwin_env kwin_args
mapfile -d '' kwin_env <"$W/kwin_env"
mapfile -d '' kwin_args <"$W/kwin_args"
env "${kwin_env[@]}" kwin_wayland_wrapper "${kwin_args[@]}" "$W/startup" >"$W/kwin.log" 2>&1 &
wrapper=$!
for _ in $(seq 150); do [ -f "$W/env" ] && break; sleep 0.1; done
[ -f "$W/env" ] || { echo "KWin didn't start; see $W/kwin.log" >&2; exit 1; }
. "$W/env"
echo "$wrapper" >"$W/wrapper.pid"
# Never a lock screen that would ask the real PAM.
if [ -d "$W/plain" ]; then
    kwin=$(pgrep -P "$wrapper" -x kwin_wayland | head -1)
    grep -qF "$W/pam/shim.so" "/proc/${kwin:-none}/maps" 2>/dev/null ||
        { echo "the test PAM isn't loaded into KWin: not running" >&2; exit 1; }
fi
"$T/forge-kwin" >>"$W/forge-kwin.log" 2>&1 &
echo $! >"$W/forge-kwin.pid"
for _ in $(seq 100); do grep -q 'attached to KWin' "$W/forge-kwin.log" && break; sleep 0.1; done
grep -q 'attached to KWin' "$W/forge-kwin.log" || { echo "forge-kwin didn't attach; see $W/forge-kwin.log" >&2; exit 1; }
if [ -n "$shell" ]; then
    "$T/forge-livewall" --still >"$W/wallpaper.log" 2>&1 &
    echo $! >"$W/wallpaper.pid"
    "$T/forge-daemon" --no-notifications --no-forged-compat --no-power-policy ${FORGE_THEME_SYNC:+--theme-sync} >"$W/daemon.log" 2>&1 &
    GDK_BACKEND=wayland "$D/shell/build/linux/x64/release/bundle/forge-shell" >"$W/shell.log" 2>&1 &
fi
if [ $# -gt 0 ]; then
    "$@"
else
    echo "ForgeDE on KWin. In another terminal:"
    echo "  export FORGE_SOCK=$FORGE_SOCK FORGE_DAEMON_SOCK=$FORGE_DAEMON_SOCK"
    echo "Logs in $W. Ctrl+C to stop."
    wait "$wrapper"
fi
EOF
)
printf '%s\0' "${kwin_env[@]}" >"$W/kwin_env"
printf '%s\0' "${kwin_args[@]}" >"$W/kwin_args"
: >"$W/forge-kwin.log"

limit=()
[[ -n ${FORGE_NESTED_TIMEOUT:-} ]] && limit=(timeout -k 3 "$FORGE_NESTED_TIMEOUT")
# Bus-activated services outlive the run and would hold a pipe open: log to
# files, and let the command's own output through.
status=0
"${limit[@]}" dbus-run-session -- bash -c "$inner" nested "$W" "$T" "$D" "$shell" "$@" 2>"$W/session.log" || status=$?
[[ $status == 0 ]] || grep -v '^dbus-daemon' "$W/session.log" | tail -15 >&2
exit $status
