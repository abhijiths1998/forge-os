#!/usr/bin/env bash
# forgede-kwin-session when things go wrong: KWin missing, failing or hanging,
# and a bridge that keeps crashing. Everything it starts is a stub that only
# exits or waits; HOME, the runtime dir and D-Bus are private.
#   tools/session-guard-test.sh
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
W=${FORGE_NESTED_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/forge-guard.XXXXXX")}
failed=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; sed 's/^/     /' "$W/$2/state/forge/session.log" 2>/dev/null | tail -8; }

stub() { # case name body
    printf '#!/bin/bash\n%s\n' "$3" >"$W/$1/bin/$2"
    chmod +x "$W/$1/bin/$2"
}
setup() { # case
    mkdir -p "$W/$1"/{bin,home,run,state,config}
    chmod 700 "$W/$1/run"
    local tool
    for tool in systemctl dbus-update-activation-environment forge-livewall; do
        stub "$1" $tool 'echo "'$tool' $*" >>"'"$W/$1"'/calls"'
    done
    stub "$1" forge-gpu-env 'exit 0'
    stub "$1" forge-kwin '[[ ${1:-} == --write-config ]] && exit 0; echo start >>"'"$W/$1"'/bridge"; exit 1'
}
run() { # case [VAR=value…]: the session; its status in $status
    local c=$W/$1
    shift
    env -i HOME="$c/home" PATH="$c/bin:/usr/bin" XDG_RUNTIME_DIR="$c/run" XDG_STATE_HOME="$c/state" \
        XDG_CONFIG_HOME="$c/config" GSETTINGS_BACKEND=memory DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent "$@" \
        timeout -k 3 40 dbus-run-session -- bash "$D/session/forgede-kwin-session" >"$c/out" 2>&1
    status=$?
}
logged() { grep -q "$2" "$W/$1/state/forge/session.log"; }

# No kwin_wayland_wrapper anywhere on PATH.
setup missing
mkdir -p "$W/missing/tools"
for t in bash env mkdir mv rm cat sed timeout dbus-run-session dbus-daemon flock sleep; do
    ln -sf "/usr/bin/$t" "$W/missing/tools/$t"
done
run missing PATH="$W/missing/bin:$W/missing/tools"
if [[ $status == 127 ]] && logged missing "KWin isn't installed"; then pass "no KWin: says so, exit 127"; else fail "no KWin: status $status" missing; fi

# KWin exits at once.
setup exits
stub exits kwin_wayland_wrapper 'echo "stub KWin: no screen"; exit 3'
start=$SECONDS
run exits
if [[ $status == 3 ]] && logged exits "failed to start (status 3)" && logged exits "no screen" && ((SECONDS - start < 10)); then
    pass "KWin fails to start: logged with its output, back to login (status 3)"
else
    fail "KWin fails: status $status after $((SECONDS - start)) s" exits
fi

# KWin hangs without ever coming up.
setup hangs
stub hangs kwin_wayland_wrapper 'trap "exit 0" TERM; sleep 30 & wait $!'
start=$SECONDS
run hangs FORGE_KWIN_START_TIMEOUT=2
if [[ $status != 0 ]] && logged hangs "did not start in time" && ((SECONDS - start < 15)); then
    pass "KWin never comes up: stopped by the watchdog (status $status)"
else
    fail "KWin hangs: status $status after $((SECONDS - start)) s" hangs
fi

# KWin is up (it runs the script) but the bridge dies every time.
setup loop
# The wrapper: runs the session script as KWin does, then stays until told.
stub loop kwin_wayland_wrapper 'trap "exit 0" TERM; bash "${@: -1}" & wait; sleep 30 & wait $!'
start=$SECONDS
run loop
n=$(wc -l <"$W/loop/bridge")
if [[ $status == 1 && $n == 5 ]] && logged loop "forge-kwin keeps crashing" && logged loop "giving up"; then
    pass "a crash-looping bridge: 5 starts, then the session ends ($((SECONDS - start)) s)"
else
    fail "bridge loop: status $status, $n starts" loop
fi

# A normal log out: status 0, nothing given up. KWin alone gets the narrowed
# driver list (on an NVIDIA-only machine), not the bridge and the apps.
setup logout
seen='echo "${__EGL_VENDOR_LIBRARY_FILENAMES:-none} ${VK_DRIVER_FILES:-none} ${QML_XHR_ALLOW_FILE_READ:-0}"'
stub logout forge-kwin '[[ ${1:-} == --write-config ]] && exit 0; '"$seen"' >'"$W/logout/bridge.env"'; sleep 1'
stub logout kwin_wayland_wrapper "$seen >$W/logout/kwin.env"'; bash "${@: -1}"; exit 0'
run logout
if [[ $status == 0 ]] && ! logged logout "giving up\|failed to start"; then pass "a normal log out exits 0"; else fail "log out: status $status" logout; fi

nvidia=$(for v in /sys/class/drm/card*/device/vendor; do cat "$v"; done 2>/dev/null | sort -u)
want='none none 1'
[[ $nvidia == 0x10de ]] && want='/usr/share/glvnd/egl_vendor.d/10_nvidia.json /usr/share/vulkan/icd.d/nvidia_icd.json 1'
if [[ $(<"$W/logout/kwin.env") == "$want" && $(<"$W/logout/bridge.env") == "none none 0" ]]; then
    pass "driver list: KWin gets '$want', the bridge none"
else
    fail "driver env: kwin '$(<"$W/logout/kwin.env")', bridge '$(<"$W/logout/bridge.env")'" logout
fi
exit $failed
