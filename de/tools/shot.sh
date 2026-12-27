#!/usr/bin/env bash
# A screenshot of ForgeDE without showing anything on your screen: hearth-comp,
# hearth-daemon and hearth-shell run nested in a headless weston (GL renderer, so
# on the real GPU) with their own runtime dir, HOME, config and session bus.
# Build first (just build).
#
#   tools/shot.sh [options]
#     --out FILE         the picture (default target/shot.png), 1920x1080;
#                        hearth-comp's log goes beside it as .log
#     --wallpaper FILE   the desktop picture
#     --light | --dark   the theme's mode (default dark)
#     --theme FILE       a theme.json
#     --config FILE      a forge.toml (idle lock and suspend are turned off)
#     --size WxH         the screen's size (default 1920x1080)
#     --new-user         no theme.json and no wallpaper chosen: what a first
#                        login gets (rotate --login is run, as the session does)
#
# The Forge wallpapers are the repo's (session/wallpapers), not the system's.
#     --wait SECS        how long the desktop gets to settle (default 5)
#     --hook CMD         run by bash inside the session before the picture, with
#                        hearthctl on PATH: hearthctl launch …, hearthctl test …
#     --env NAME=VALUE   for hearth-comp's environment (repeatable), e.g.
#                        FORGE_GLASS_FAIL=shader or FORGE_GLASS_DUMP=DIR
#     --data DIR         more system data (applications/, icons/) for the
#                        session, before the machine's own
#     --stub CMD         run by bash in the session before hearth-daemon, to
#                        stand in for hardware: the daemon's system bus is
#                        then the session's private one
#     --notifications    hearth-daemon serves notifications, on the private
#                        session bus (notify-send then shows toasts)
#     --daemon-env NAME=VALUE, --shell-env NAME=VALUE
#                        for hearth-daemon's or hearth-shell's environment
#     --host-shot        also <out>-host.png: what the host got on screen, so
#                        with partial redraws (stale pixels show; the other
#                        picture is always drawn afresh). $HOST_SHOT in --hook
#                        takes one at that moment.
#     --compare REF      also write <out>-compare.png: REF left, result right
#     --bench            also report frame times and the frames an idle
#                        desktop draws in 10 s
#     --keep             leave it running and print how to talk to it
#     --stop DIR         stop a --keep run
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
B="${CARGO_TARGET_DIR:-$D/target}/release"
SHELL_BIN="$D/shell/build/linux/x64/release/bundle/hearth-shell"

die() { echo "shot.sh: $*" >&2; exit 1; }

# Ends every process of one run, and nothing else: they all carry
# FORGE_SHOT_ID=<its folder> in their environment.
stop_run() {
    local id=$1 sig p pids
    # The session bus goes second: hearth-daemon spins, deaf to SIGTERM, if it
    # loses the bus first. (0 = only wait.)
    for sig in FIRST 0 0 TERM 0 0 KILL; do
        pids=()
        for p in /proc/[0-9]*; do
            grep -qzxF "FORGE_SHOT_ID=$id" "$p/environ" 2>/dev/null || continue
            [[ $sig == FIRST && $(cat "$p/comm" 2>/dev/null) == dbus-daemon ]] && continue
            pids+=("${p#/proc/}")
        done
        ((${#pids[@]})) || [[ $sig == FIRST ]] || break
        ((${#pids[@]})) && kill -s "${sig/FIRST/TERM}" "${pids[@]}" 2>/dev/null
        sleep 0.4
    done
    # The X display hearth-comp's Xwayland took: its lock names hearth-comp.
    local lock n
    [[ -f $id/comp.pid ]] || return 0
    for lock in /tmp/.X*-lock; do
        [[ $(tr -d ' ' <"$lock" 2>/dev/null) == "$(<"$id/comp.pid")" ]] || continue
        n=${lock#/tmp/.X}
        rm -f "$lock" "/tmp/.X11-unix/X${n%-lock}"
    done
}

out="$D/target/shot.png" wallpaper="" mode="" theme="" config="" wait=5 hook="" compare="" bench=0 keep=0 extra=() host=0 new_user=0 size=1920x1080
datadir="" stub="" daemon_env=() shell_env=() no_notif=--no-notifications
while (($#)); do
    case $1 in
    --light) mode=light ;;
    --dark) mode=dark ;;
    --bench) bench=1 ;;
    --host-shot) host=1 ;;
    --notifications) no_notif="" ;;
    --new-user) new_user=1 ;;
    --keep) keep=1 ;;
    --out | --wallpaper | --theme | --config | --wait | --hook | --compare | --env | --stop | --size | --data | --stub | --daemon-env | --shell-env)
        (($# > 1)) || die "$1 needs a value"
        case $1 in
        --out) out=$2 ;;
        --wallpaper) wallpaper=$2 ;;
        --theme) theme=$2 ;;
        --config) config=$2 ;;
        --wait) wait=$2 ;;
        --hook) hook=$2 ;;
        --compare) compare=$2 ;;
        --size) size=$2 ;;
        --env) extra+=("$2") ;;
        --data) datadir=$2 ;;
        --stub) stub=$2 ;;
        --daemon-env) daemon_env+=("$2") ;;
        --shell-env) shell_env+=("$2") ;;
        --stop)
            [[ -f $2/shot-run ]] || die "$2 is not a shot.sh run"
            stop_run "$2"
            rm -rf "$2"
            exit 0
            ;;
        esac
        shift
        ;;
    -h | --help) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1 (--help)" ;;
    esac
    shift
done

for f in "$B/hearth-comp" "$B/hearth-daemon" "$B/hearthctl" "$SHELL_BIN"; do
    [[ -x $f ]] || die "$f is missing: just build"
done
for c in weston dbus-daemon setsid python3; do command -v "$c" >/dev/null || die "$c is not installed"; done
for f in "$wallpaper" "$theme" "$config" "$compare"; do
    [[ -z $f || -f $f ]] || die "no such file: $f"
done
if [[ -n $compare ]]; then python3 -c 'import PIL' 2>/dev/null || die "--compare needs python-pillow"; fi
[[ -n $wallpaper ]] && wallpaper=$(realpath "$wallpaper")
out=$(realpath -m "$out")
mkdir -p "$(dirname "$out")"

W=$(mktemp -d "${TMPDIR:-/tmp}/hallmark.XXXXXX") || die "mktemp"
: >"$W/shot-run"
mkdir -p "$W/home" "$W/config/forge" "$W/data" "$W/cache" "$W/state"
mkdir -m 700 "$W/run"
mkdir -p "$W/system"
[[ -n $datadir ]] && { cp -r "$datadir/." "$W/system/" || die "--data"; }
ok=0
cleanup() {
    [[ -f $W/comp.log ]] && cp "$W/comp.log" "${out%.png}.log"
    if ((!ok)); then
        for f in "$W"/*.log; do echo "--- $f" >&2; tail -n 15 "$f" >&2; done
    fi
    ((ok && keep)) && return
    stop_run "$W"
    rm -rf "$W"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- config and theme ---
toml="$W/config/forge/forge.toml"
if [[ -n $config ]]; then cp "$config" "$toml"; else "$B/hearthctl" config defaults >"$toml"; fi
# A locked or suspended picture is of no use, and nothing may ask for a password.
sed -i 's/^\(lock_after_secs\|screen_off_after_secs\|suspend_after_secs\) *=.*/\1 = 0/; s/^lock_on_suspend *=.*/lock_on_suspend = false/' "$toml"
[[ -n $theme ]] && cp "$theme" "$W/config/forge/theme.json"
python3 - "$toml" "$W/config/forge/theme.json" "$mode" "$wallpaper" "$new_user" <<'EOF' || die "config"
import json, pathlib, re, sys
toml, theme, mode, wallpaper = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4]
new_user = sys.argv[5] == "1"
data = json.loads(theme.read_text()) if theme.exists() else {"dark": True, "accent": "#7F8EF5"}
if mode:
    data["dark"] = mode == "dark"
if not new_user:
    theme.write_text(json.dumps(data))
text = toml.read_text()
def appearance(key, value):
    global text
    line = f"{key} = {value}"
    text, n = re.subn(rf"(?m)^{key} *=.*$", lambda _: line, text)
    if not n:
        if re.search(r"(?m)^\[appearance\]", text):
            text = re.sub(r"(?m)^\[appearance\].*$", lambda m: m[0] + "\n" + line, text)
        else:
            text += f"\n[appearance]\n{line}\n"
if wallpaper:
    appearance("wallpaper", json.dumps(wallpaper))
if mode:
    appearance("dark", "true" if mode == "dark" else "false")
toml.write_text(text)
EOF

cat >"$W/dbus.conf" <<EOF
<busconfig>
  <type>session</type>
  <listen>unix:path=$W/run/bus</listen>
  <auth>EXTERNAL</auth>
  <!-- No service folders: nothing (portals, keyrings) is started by D-Bus. -->
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
EOF

# --- the session: an environment of its own, nothing of yours in it ---
session=(env -i "PATH=$B:$PATH" "LANG=${LANG:-C.UTF-8}" "USER=${USER:-$(id -un)}" SHELL=/bin/sh
    "HOME=$W/home" "XDG_RUNTIME_DIR=$W/run" "XDG_CONFIG_HOME=$W/config" "XDG_DATA_HOME=$W/data"
    "XDG_CACHE_HOME=$W/cache" "XDG_STATE_HOME=$W/state" "FORGE_CONFIG=$toml" "FORGE_SHOT_ID=$W"
    "DBUS_SESSION_BUS_ADDRESS=unix:path=$W/run/bus" "DBUS_SYSTEM_BUS_ADDRESS=unix:path=$W/no-system-bus"
    "FORGE_SYSTEM_WALLPAPERS=$D/session/wallpapers"
    "XDG_DATA_DIRS=$W/system:/usr/local/share:/usr/share"
    ${TZ:+"TZ=$TZ"}
    XDG_CURRENT_DESKTOP=Forge XDG_SESSION_TYPE=wayland GSETTINGS_BACKEND=memory NO_AT_BRIDGE=1 NO_COLOR=1)
[[ -e /proc/driver/nvidia/version ]] && session+=(GBM_BACKEND=nvidia-drm __GLX_VENDOR_LIBRARY_NAME=nvidia)

wait_for() { # description, command…
    local what=$1 i
    shift
    for ((i = 0; i < 100; i++)); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    die "timed out waiting for $what"
}

setsid "${session[@]}" dbus-daemon --nofork --config-file="$W/dbus.conf" </dev/null >"$W/dbus.log" 2>&1 &
wait_for "the session bus" test -S "$W/run/bus"
debug=()
((host)) && debug=(--debug) # lets weston-screenshooter read the screen
setsid "${session[@]}" weston "${debug[@]}" --backend=headless --renderer=gl --shell=kiosk --no-config --idle-time=0 \
    --width="${size%x*}" --height="${size#*x}" --socket=forge-host </dev/null >"$W/weston.log" 2>&1 &
wait_for "weston" test -S "$W/run/forge-host"

comp_env=(WAYLAND_DISPLAY=forge-host FORGE_TEST_INPUT=1 "RUST_LOG=hearth_comp=info,smithay=info,warn")
((bench)) && comp_env+=(FORGE_FRAME_STATS=1)
((${#extra[@]})) && comp_env+=("${extra[@]}")
setsid "${session[@]}" "${comp_env[@]}" "$B/hearth-comp" --nested </dev/null >"$W/comp.log" 2>&1 &
echo $! >"$W/comp.pid"
wait_for "hearth-comp" grep -q 'ForgeDE on ' "$W/comp.log"
wl=$(sed -n 's/.*ForgeDE on \([^ ]*\) (IPC .*/\1/p' "$W/comp.log" | head -1)
sock=$(sed -n 's/.*ForgeDE on [^ ]* (IPC \([^)]*\)).*/\1/p' "$W/comp.log" | head -1)
inside=("${session[@]}" "WAYLAND_DISPLAY=$wl" "FORGE_SOCK=$sock" "FORGE_DAEMON_SOCK=$W/run/daemon.sock"
    GDK_BACKEND=wayland FORGE_TEST_INPUT=1)
# weston-screenshooter writes into the folder it runs in.
((host)) && inside+=("HOST_SHOT=cd $W && WAYLAND_DISPLAY=forge-host weston-screenshooter")

if [[ -n $stub ]]; then
    setsid "${inside[@]}" bash -c "$stub" </dev/null >"$W/stub.log" 2>&1 &
    sleep 1.5
fi
# With stand-ins for hardware, the daemon finds them on the session's bus.
[[ -n $stub ]] && daemon_env+=("DBUS_SYSTEM_BUS_ADDRESS=unix:path=$W/run/bus")
setsid "${inside[@]}" ${daemon_env[@]+"${daemon_env[@]}"} "$B/hearth-daemon" ${no_notif:+"$no_notif"} --no-forged-compat --no-power-policy </dev/null >"$W/daemon.log" 2>&1 &
wait_for "hearth-daemon" test -S "$W/run/daemon.sock"
setsid "${inside[@]}" ${shell_env[@]+"${shell_env[@]}"} "$SHELL_BIN" </dev/null >"$W/shell.log" 2>&1 &
shell_pid=$!
((new_user)) && { "${inside[@]}" "$B/hearthctl" wallpaper rotate --login </dev/null >"$W/login.log" 2>&1 || die "rotate --login"; }
sleep "$wait"
kill -0 "$shell_pid" 2>/dev/null || die "hearth-shell exited"

if [[ -n $hook ]]; then
    "${inside[@]}" bash -c "$hook" </dev/null >"$W/hook.log" 2>&1
    status=$?
    cat "$W/hook.log"
    ((status == 0)) || die "the hook failed ($status)"
    sleep 1.5
fi

# --- the picture ---
if ((host)); then
    (cd "$W" && "${session[@]}" WAYLAND_DISPLAY=forge-host weston-screenshooter) || die "weston-screenshooter"
    # The newest, as --hook may have taken some too.
    cp "$(ls -t "$W"/wayland-screenshot-*.png | head -1)" "${out%.png}-host.png" || die "no host picture"
    i=0
    for f in $(ls -tr "$W"/wayland-screenshot-*.png); do cp "$f" "${out%.png}-host-$((i += 1)).png"; done
fi
"${inside[@]}" "$B/hearthctl" screenshot "$W/shot.png" >/dev/null || die "screenshot"
wait_for "the screenshot" grep -qF "screenshot saved to $W/shot.png" "$W/comp.log"
cp "$W/shot.png" "$out"
echo "picture: $out"

if [[ -n $compare ]]; then
    python3 - "$compare" "$out" "${out%.png}-compare.png" <<'EOF' || die "compare"
import sys
from PIL import Image
ref, shot = (Image.open(p).convert("RGB") for p in sys.argv[1:3])
if ref.size != shot.size:
    ref = ref.resize(shot.size, Image.LANCZOS)
w, h = shot.size
both = Image.new("RGB", (w * 2 + 8, h), (255, 0, 255))
both.paste(ref, (0, 0))
both.paste(shot, (w + 8, 0))
both.save(sys.argv[3])
EOF
    echo "compare: ${out%.png}-compare.png (reference left)"
fi

grep -m1 -o 'GL Renderer: .*' "$W/comp.log" || grep -m1 -i 'renderer' "$W/comp.log"

# --- frame times ---
frames() { grep -c ' frame [0-9.]* ms' "$W/comp.log"; }
if ((bench)); then
    before=$(frames)
    # The pointer on the move, so there are frames to time.
    for ((i = 0; i < 150; i++)); do
        "${inside[@]}" "$B/hearthctl" test pointer $((300 + i * 8)) $((300 + i % 40 * 10)) >/dev/null
        sleep 0.012
    done
    sleep 0.5
    sed -n 's/.* frame \([0-9.]*\) ms.*/\1/p' "$W/comp.log" | tail -n +$((before + 1)) | sort -n | awk '
        { t[NR] = $1 }
        END {
            if (!NR) { print "frame time: no frames"; exit }
            printf "frame time (full redraw, GPU done): %d frames, median %.2f ms, p95 %.2f ms, max %.2f ms\n",
                NR, t[int((NR + 1) / 2)], t[int(NR * 0.95 + 0.5)], t[NR]
        }'
    sleep 3
    before=$(frames)
    sleep 10
    echo "idle: $(($(frames) - before)) frames in 10 s"
fi

ok=1
if ((keep)); then
    echo "left running (logs in $W):"
    # The run's own home and config too: hearthctl and the apps answer from the
    # caller's environment, which must never lead to the real ones.
    echo "  export HOME=$W/home XDG_CONFIG_HOME=$W/config XDG_STATE_HOME=$W/state XDG_DATA_HOME=$W/data XDG_CACHE_HOME=$W/cache FORGE_CONFIG=$toml XDG_RUNTIME_DIR=$W/run WAYLAND_DISPLAY=$wl FORGE_SOCK=$sock FORGE_DAEMON_SOCK=$W/run/daemon.sock DBUS_SESSION_BUS_ADDRESS=unix:path=$W/run/bus FORGE_SHOT_ID=$W"
    echo "stop it with: $D/tools/shot.sh --stop $W"
fi
