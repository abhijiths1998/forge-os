#!/usr/bin/env bash
# What the waiting process (linux/runner/waiting.cc) takes for a change, tried
# on the built program with a home, runtime folder and session bus of its own
# and no display: there, starting the app just ends the process.
# Build first (flutter build linux --release). Usage: test/waiting.sh
set -u
bin=$(cd "$(dirname "$0")/.." && pwd)/build/linux/x64/release/bundle/daymark
[[ -x $bin ]] || { echo "not built: $bin" >&2; exit 1; }
[[ ${1:-} == --inside ]] || exec dbus-run-session -- "$0" --inside
unset WAYLAND_DISPLAY DISPLAY

t=$(mktemp -d)
trap 'rm -r "$t"' EXIT
export HOME=$t/home XDG_DATA_HOME=$t/data XDG_CONFIG_HOME=$t/config XDG_RUNTIME_DIR=$t/run
cal=$XDG_DATA_HOME/forgeos/calendar
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$cal" "$XDG_DATA_HOME/daymark"
mkdir -m 700 "$XDG_RUNTIME_DIR"

fail=0
# name, "waits" or "runs", then the times (date -d) of the state file, the
# calendar and its folder.
try() {
    local name=$1 want=$2 got=runs pid
    printf '[wake]\nnext=0\nupto=0\n' >"$XDG_DATA_HOME/daymark/wake"
    : >"$cal/personal.ics"
    touch -d "$3" "$XDG_DATA_HOME/daymark/wake"
    touch -d "$4" "$cal/personal.ics"
    touch -d "$5" "$cal"
    "$bin" --background >/dev/null 2>&1 &
    pid=$!
    sleep 3
    [[ $(cat /proc/$pid/cmdline 2>/dev/null | tr '\0' ' ') == *"--background "* ]] && got=waits
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    if [[ $got == "$want" ]]; then echo "ok   $name"; else echo "FAIL $name: $got"; fail=1; fi
}

try "nothing new" waits '-1 minute' '-1 hour' '-1 hour'
try "a calendar changed since" runs '-1 hour' '-1 minute' '-2 hours'
try "a calendar dated 6 h ahead" waits '-1 minute' '+6 hours' '-1 hour'
try "the folder dated 6 h ahead" waits '-1 minute' '-1 hour' '+6 hours'
try "a state file dated 6 h ahead" waits '+6 hours' '-1 hour' '-1 hour'
try "everything dated 6 h ahead" waits '+6 hours' '+6 hours' '+6 hours'
exit "$fail"
