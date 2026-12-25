#!/usr/bin/env bash
# Idle, lock screen, lid, power button, keep awake, on a real KWin with its
# real screen locker and greeter. Run through tools/kwin-e2e.sh (systemctl is
# a stub there and PAM only knows "forge-test"; nothing real is touched).
set -u
. "$(dirname "$0")/lib.sh"
SYSTEMCTL_LOG=$W/systemctl.log
[[ $(command -v systemctl) == "${STUB_BIN:?}/systemctl" ]] || { echo "FAIL systemctl isn't the stub: not running"; exit 1; }
: >"$SYSTEMCTL_LOG"

locked() { state | grep -q '\[locked\]'; }
dark() { kscreen-doctor --dpms show 2>&1 | grep -q ': off'; }
lit() { kscreen-doctor --dpms show 2>&1 | grep -q ': on'; }
suspends() { grep -c suspend "$SYSTEMCTL_LOG"; }
move() { "$F" test pointer "$((100 + RANDOM % 500))" "$((100 + RANDOM % 300))"; }
# No timers (idle must not lock again while the next thing is set up).
calm() { printf '[idle]\nlock_after_secs=0\nscreen_off_after_secs=0\n[power.battery_idle]\nlock_after_secs=0\nscreen_off_after_secs=0\nsuspend_after_secs=0\n' | config; }
timers() { # lock off
    printf '[idle]\nlock_after_secs=%s\nscreen_off_after_secs=%s\n' "$1" "$2" | config
}
# Nothing is typed unless what checks it has the test PAM: with the real one,
# three wrong tries lock the user's account.
exec 3>&1 # (wait_for hides what its condition prints)
fake_pam() {
    local p kwin
    # The worker of this session's KWin: worker < greeter < KWin < wrapper.
    kwin=$(pgrep -P "$(<"$W/wrapper.pid")" -x kwin_wayland | head -1)
    for p in $(pgrep -f "kscreenlocker_worker kde $USER"); do
        descends "$p" "${kwin:-none}" || continue
        [[ -e $W/pam/loaded.$p ]] || { echo "FAIL the lock screen has the real PAM: stopping" >&3; exit 1; }
        return 0
    done
    return 1
}
descends() { # pid ancestor
    local p=$1
    while [[ -n $p && $p -gt 1 ]]; do
        [[ $p != "$2" ]] || return 0
        p=$(ps -o ppid= -p "$p" | tr -d ' ')
    done
    return 1
}
# The password, typed into the real greeter.
type_password() { fake_pam || return 1; for k in 33 24 19 34 18 12 20 18 31 20; do key $k; done; key 28; }
unlock() {
    local _
    for _ in 1 2 3; do
        wait_for 5 fake_pam
        sleep 0.3
        type_password
        wait_for 4 '! locked' && return 0
    done
    return 1
}
greeter() { pgrep -f "${KWIN_ROOT_PATTERN}/kscreenlocker_greet"; }
# What `loginctl lock-session` / `unlock-session` make logind send.
logind() { busctl --address="$DBUS_SYSTEM_BUS_ADDRESS" call org.freedesktop.login1 /org/freedesktop/login1/session/_1 org.forgeos.Test Emit s "$1"; }

"$F" on-battery off
calm
: >"$W/events"
"$F" watch comp >"$W/events" 2>&1 &
watcher=$!

# --- the lock screen itself ---------------------------------------------------
# The user's theme and wallpaper, which the greeter reads as it starts.
python3 -I -c 'import sys; from PIL import Image; Image.new("RGB", (64, 36), (230, 170, 60)).save(sys.argv[1])' "$W/paper.png"
printf '{"dark": true, "accent": "#30A46C"}\n' >"$XDG_CONFIG_HOME/forge/theme.json"
"$F" wallpaper set "$W/paper.png" >"$W/wp.log" 2>&1
shows() { python3 -I "$D/crates/forge-kwin/tests/session/capture.py" "$W/lock.png" >/dev/null 2>&1 && (($(python3 -I "$D/crates/forge-kwin/tests/theme/pixels.py" "$W/lock.png" "$1") > $2)); }
"$F" lock
check "lock locks, and the reply comes once it has" 'locked' 1
check "Event::Locked fires" 'grep -q "Locked { locked: true }" "$W/events"'
wait_for 5 'pgrep -f "kscreenlocker_worker kde $USER" >/dev/null'
sleep 0.5
check "the lock screen uses the theme's accent" 'shows "#30A46C" 300' 6
# The wallpaper (230,170,60), under the 35% darkening.
check "and shows the wallpaper" 'shows "#956E22" 500000' 6
wait_for 5 fake_pam || { echo "FAIL no lock screen worker"; exit 1; }
key 30; key 31; key 28
sleep 2
check "a wrong password doesn't unlock" 'locked' 1
old=$(greeter | head -1)
kill -KILL "$old"
sleep 1
check "a crashed greeter leaves the session locked" 'locked' 1
check "and another one is started" '[[ -n $(greeter | grep -vx '"$old"') ]]'
check "the password unlocks" 'unlock' 1
check "Event::Locked false" 'grep -q "Locked { locked: false }" "$W/events"'
key 125+38
check "Super+L locks" 'locked'
unlock || fail "unlock after Super+L"

# --- idle ---------------------------------------------------------------------
move
timers 2 4
check "idle locks after lock_after_secs" 'locked' 8
check "then turns the screens off" 'dark' 8
move
check "input turns them on again" 'lit'
calm
unlock || fail "unlock after idle"

"$F" keep-awake on
check "keep awake is reported" 'grep -q "KeepAwake { enabled: true }" "$W/events"'
move
timers 2 2
sleep 4
check "keep awake holds off lock and screen off" '! locked && lit' 1
"$F" keep-awake off
check "and releasing it lets them happen" 'locked && dark' 8
move; calm; unlock || fail "unlock after keep awake"

app "$TERMINAL" >"$W/terminal.log" 2>&1 &
term=$!
check "a terminal opened" '[[ -n $(idof org.forgeos.terminal) ]]' 8
"$F" fullscreen "$(idof org.forgeos.terminal)"
move
timers 2 0
sleep 4
check "a fullscreen window holds off idle" '! locked' 1
"$F" fullscreen "$(idof org.forgeos.terminal)"
check "leaving fullscreen lets it lock" 'locked' 8
calm; unlock || fail "unlock after fullscreen"
kill "$term"

app python3 -I "$D/crates/forge-kwin/tests/session/inhibit_probe.py" >"$W/probe.log" 2>&1 &
probe=$!
check "the idle-inhibiting app opened" '[[ -n $(idof "Inhibit probe") ]]' 8
sleep 1
move
timers 2 0
sleep 4
check "an app's idle inhibitor (video, game) is honoured" '! locked' 1
kill "$probe"
check "and it locks once the app is gone" 'locked' 8
calm; unlock || fail "unlock after inhibitor"

# --- battery timers and suspend (systemctl is a stub) ----------------------------
move
n=$(suspends)
printf '[idle]\nlock_after_secs=0\nscreen_off_after_secs=0\n[power.battery_idle]\nlock_after_secs=0\nscreen_off_after_secs=0\nsuspend_after_secs=2\n' | config
sleep 3
check "plugged in, the battery timers don't count" "(( \$(suspends) == $n ))" 1
"$F" on-battery on
check "on battery, suspend_after_secs suspends" "(( \$(suspends) > $n ))" 8
check "locked before sleeping (lock_on_suspend)" 'tail -1 "$SYSTEMCTL_LOG" | grep -q locked'
"$F" on-battery off
calm; unlock || fail "unlock after suspend"

# --- lid (the virtual screen counts as another screen) and power button -------
lid_config() { printf '[idle]\nlock_after_secs=0\nscreen_off_after_secs=0\n[power]\nlid_external_screen="%s"\npower_button="%s"\n' "$1" "$2" | config; }
lid_config suspend menu
n=$(suspends)
"$F" lid closed
check "closing the lid runs its action (suspend)" "(( \$(suspends) > $n )) && locked" 8
"$F" lid open
lid_config nothing menu
unlock || fail "unlock after lid"
m=$(grep -c TogglePowerMenu "$W/events")
key 116
check "power button: the menu" "(( \$(grep -c TogglePowerMenu '$W/events') > $m ))"
lid_config nothing screen-off
key 116
check "power button: screen off" 'dark'
move
lid_config nothing suspend
n=$(suspends)
key 116
check "power button: suspend, locked first" "(( \$(suspends) > $n )) && locked" 8
move; calm; unlock || fail "unlock after power button"

# --- another program on the bus can't say what the lock state is ---------------
saver() { busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver GetActive 2>/dev/null; }
forge_signal() { dbus-send --session --type=signal /x org.freedesktop.ScreenSaver.ActiveChanged "boolean:$1"; sleep 0.5; }
move
forge_signal true
check "a forged 'locked' signal changes nothing" '! locked' 1
timers 2 0
check "and idle still locks after it" '[[ $(saver) == "b true" ]]' 8
calm
forge_signal false
check "a forged 'unlocked' signal changes nothing" 'locked && [[ $(saver) == "b true" ]]' 1
unlock || fail "unlock after forged signals"
check "no lock marker once unlocked" '[[ ! -e $XDG_RUNTIME_DIR/forge-kwin.locked ]]'

# --- what a locked screen refuses ----------------------------------------------
app "$TERMINAL" >"$W/terminal2.log" 2>&1 &
term=$!
check "a terminal opened again" '[[ -n $(idof org.forgeos.terminal) ]]' 8
id=$(idof org.forgeos.terminal)
count() { state | grep -c org.forgeos.terminal; }
# Only the title: what follows it is the window's flags, which locking changes.
title() { "$F" state | grep org.forgeos.terminal | head -1 | sed 's/.* — //; s/ \(focused\|minimized\|maximized\|fullscreen\|x11\)[a-z0-9,]*$//; s/ $//'; }
before=$(count)
wait_for 4 '[[ -n $(title) ]]'
open_title=$(title)
"$F" lock
check "locked, with a window open" 'locked && [[ -f $XDG_RUNTIME_DIR/forge-kwin.locked ]]'
check "window titles are hidden while locked" '[[ -n $open_title && -z $(title) ]]' 1
key 125+28
sleep 2
check "Super+Return opens nothing while locked" '(( $(count) == before ))' 1
check "no screenshot of a locked screen" '! "$F" screenshot "$W/locked.png" && [[ ! -e $W/locked.png ]]' 1
check "nor of a window behind it" '! "$F" screenshot "$W/locked-w.png" --window "$id" && [[ ! -e $W/locked-w.png ]]' 1
check "nor may a window be closed" '! "$F" close "$id" && (( $(count) == before ))' 1
unlock || fail "unlock after refusals"
check "titles come back after unlocking" '[[ $(title) == "$open_title" ]]'
kill "$term"

# --- KWin dies while locked ---------------------------------------------------
"$F" lock
check "locked again" 'locked'
attached=$(grep -c "attached to KWin" "$W/forge-kwin.log")
# The worst case: told it is unlocked just before the crash. And the new KWin
# must never say it is unlocked, not even before the bridge is back.
forge_signal false
: >"$W/unlocked-after-crash"
(
    for _ in $(seq 150); do
        [[ $(saver) != "b false" ]] || echo . >>"$W/unlocked-after-crash"
        sleep 0.05
    done
) &
poll=$!
kill -9 "$(pgrep -P "$(<"$W/wrapper.pid")" -x kwin_wayland)"
check "KWin restarted and the bridge came back" "(( \$(grep -c 'attached to KWin' '$W/forge-kwin.log') > $attached ))" 15
check "the new KWin is locked again" 'locked && [[ $(saver) == "b true" ]]' 8
wait "$poll"
check "and was never unlocked on the way" '[[ ! -s $W/unlocked-after-crash ]]' 1
check "and can be unlocked" 'unlock' 1

# --- a broken theme must not open the session ----------------------------------
echo 'this is not QML' >"$XDG_DATA_HOME/plasma/shells/org.forgeos.lockscreen/contents/lockscreen/LockScreen.qml"
"$F" lock
sleep 3
type_password
sleep 1
check "a broken lock theme still leaves the session locked" 'locked' 1
logind Unlock
check "and loginctl unlock-session is still a way out" '! locked' 8
logind Lock
check "loginctl lock-session locks" 'locked' 8

kill "$watcher" 2>/dev/null
exit $failed
