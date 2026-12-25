#!/usr/bin/env bash
# End to end on a real KWin, driven by the real forgectl. Run inside the harness:
#
#   KWIN_ROOT=… FORGE_TEST_INPUT=1 KWIN_WAYLAND_NO_PERMISSION_CHECKS=1 \
#     FORGE_NESTED_TIMEOUT=100 tools/nested-kwin.sh crates/forge-kwin/tests/e2e.sh
#
# (the permission switch is for synthetic input only; screenshots go through
# KWin's real permission check).
set -u
D=$(cd "$(dirname "$0")/../../.." && pwd)
F=${FORGECTL:-$D/target/release/forgectl}
W=${FORGE_NESTED_DIR:?run me inside tools/nested-kwin.sh}
TERMINAL=${TERMINAL_APP:-$HOME/.local/bin/forge-terminal}
failed=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; "$F" state | sed 's/^/     /'; }
# check "what" 'condition': retried for 3 s.
check() {
    for _ in $(seq 30); do
        if eval "$2" >/dev/null 2>&1; then pass "$1"; return; fi
        sleep 0.1
    done
    fail "$1"
}
state() { "$F" state; }
line() { state | grep "org.forgeos.terminal"; }
active() { state | grep -q "^workspaces:.*\*$1("; }
size() { rm -f "$W/shot.png"; "$F" screenshot "$W/shot.png" "$@" >/dev/null && file -b "$W/shot.png" | grep -o '[0-9]* x [0-9]*'; }
winsize() { size --window "$id"; }
# evdev codes: Super 125, Shift 42, 1-9 = 2-10, Q 16, F9 67, Left 105.
key() { "$F" test key "$1"; }
terminal() {
    env -u LD_LIBRARY_PATH -u QT_PLUGIN_PATH GDK_BACKEND=wayland "$TERMINAL" >>"$W/terminal.log" 2>&1 &
    for _ in $(seq 100); do line >/dev/null 2>&1 && break; sleep 0.1; done
    id=$(line | sed 's/.*\[\([0-9]*\)\].*/\1/')
}

: >"$W/events"
"$F" watch comp >"$W/events" 2>&1 &
watcher=$!
terminal
check "state lists the window" 'line | grep -q "ws1 .*focused"'

"$F" workspace 2
check "switch workspace" 'active 2'
"$F" workspace prev
check "previous workspace" 'active 1'
"$F" move-to 3 "$id"
check "move to workspace" 'line | grep -q " ws3 " && state | grep -q "3(1)"'
"$F" focus "$id"
check "focus follows the window there" 'active 3 && line | grep -q focused'
"$F" move-to 1 && "$F" workspace 1
check "move back" 'line | grep -q "ws1 .*focused"'

sleep 0.3
before=$(winsize)
"$F" snap left
check "snap left is half the screen (788 x 884): from $before" '[[ $(winsize) == "788 x 884" ]]'
"$F" snap restore
check "restore gives the old size ($before)" '[[ $(winsize) == "$before" ]]'
"$F" maximize
check "maximize" 'line | grep -q maximized && [[ $(winsize) == "1600 x 900" ]]'
"$F" maximize
check "unmaximize" '! line | grep -q maximized && [[ $(winsize) == "$before" ]]'
"$F" fullscreen
check "fullscreen" 'line | grep -q fullscreen'
"$F" fullscreen
check "leave fullscreen" '! line | grep -q fullscreen'

"$F" minimize
check "minimize" 'line | grep -q minimized && ! line | grep -q focused'
"$F" focus "$id"
check "focus brings it back" 'line | grep -q focused && ! line | grep -q minimized'

check "screen screenshot is 1600 x 900" '[[ $(size) == "1600 x 900" ]]'
check "region screenshot is 300 x 200" '[[ $(size --region 10,20,300,200) == "300 x 200" ]]'

check "events reach a subscriber" 'grep -q "^Workspaces" "$W/events" && grep -q "^Toplevels .*org.forgeos.terminal" "$W/events" && grep -q "^Outputs" "$W/events"'

key 125+3
check "keybind Super+2" 'active 2'
key 125+2
check "keybind Super+1" 'active 1'
key 125+42+4
check "keybind Super+Shift+3 moves the window" 'line | grep -q " ws3 "'
"$F" move-to 1 "$id"; "$F" focus "$id"
key 125+105
check "keybind Super+Left snaps" '[[ $(winsize) == "788 x 884" ]]'
"$F" snap restore
: >"$W/events.mark"; n=$(grep -c "ToggleLauncher" "$W/events")
key 125
check "Super alone opens the launcher" '[[ $(grep -c ToggleLauncher "$W/events") -gt $n ]]'
n=$(grep -c "ToggleLauncher" "$W/events")
key 125+3; key 125+2
sleep 0.5
check "Super in a combo doesn't" '[[ $(grep -c ToggleLauncher "$W/events") -eq $n ]]'

check "tiling toggles on and off" '"$F" tiling && "$F" tiling'
check "lock says why it cannot" '"$F" lock 2>&1 | grep -q "lock"'
check "unknown window is an error" '"$F" focus 999 2>&1 | grep -q "no window 999"'

# Hot reload: six workspaces, one binding added, one removed.
cfg="$XDG_CONFIG_HOME/forge/forge.toml"
"$F" config defaults | sed -e '/^\[workspaces\]/,/^\[/ s/^count = 4/count = 6/' \
    -e 's/^"Super+3" = "workspace 3"/"Super+F9" = "workspace 5"/' >"$cfg.new"
mv "$cfg.new" "$cfg"
check "forge.toml reload: 6 workspaces" 'state | grep -q "^workspaces:.* 6(0)"'
check "ConfigReloaded event" 'grep -q "^ConfigReloaded" "$W/events"'
sleep 0.5
key 125+67
check "new binding works" 'active 5'
"$F" workspace 1
key 125+4; sleep 0.5
check "removed binding is gone" 'active 1'
rm "$cfg"; "$F" reload
check "back to 4 workspaces" 'state | grep -q "4([0-9])$"'

# KWin crashes; its wrapper starts another and the bridge picks it up.
attached=$(grep -c "attached to KWin" "$W/forge-kwin.log")
kill -9 "$(pgrep -P "$(<"$W/wrapper.pid")" -x kwin_wayland)"
check "re-attached after a KWin restart" '[[ $(grep -c "attached to KWin" "$W/forge-kwin.log") -gt $attached ]]'
sleep 0.5
terminal
check "windows are listed again" 'line'
key 125+3
check "keybinds work again" 'active 2'
key 125+2
"$F" focus "$id"
key 125+16
check "keybind Super+Q closes" '! line'
terminal
"$F" close "$id"
check "forgectl close" '! line'

# Idle cost, with a subscriber connected.
pid=$(<"$W/forge-kwin.pid")
terminal
sleep 2
ticks() { awk '{print $14+$15}' "/proc/$pid/stat"; }
t0=$(ticks); sleep 10; t1=$(ticks)
echo "MEASURE $(awk '/^Pss:/{p=$2} /^Rss:/{r=$2} END{printf "PSS %.1f MB, RSS %.1f MB", p/1024, r/1024}' "/proc/$pid/smaps_rollup"), CPU $((t1 - t0)) ticks in 10 s, threads $(ls "/proc/$pid/task" | wc -l)"

start=$(date +%s%N)
kill -TERM "$pid"
while [[ -d /proc/$pid ]] && ! grep -q '^State:.*Z' "/proc/$pid/status" 2>/dev/null; do sleep 0.02; done
ms=$((($(date +%s%N) - start) / 1000000))
echo "MEASURE SIGTERM exit in $ms ms"
check "SIGTERM exits in under 1 s and removes the socket" '[[ $ms -lt 1000 && ! -e $FORGE_SOCK ]]'

kill "$watcher" 2>/dev/null
exit $failed
