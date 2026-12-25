# Shared by the tests that run inside tools/nested-kwin.sh.
D=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
F=${FORGECTL:-$D/target/release/forgectl}
W=${FORGE_NESTED_DIR:?run me inside tools/nested-kwin.sh}
CFG=$XDG_CONFIG_HOME/forge/forge.toml
failed=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; "$F" state 2>&1 | sed 's/^/     /'; }
# wait_for seconds 'condition'
wait_for() {
    local end=$(($(date +%s%N) + $1 * 1000000000))
    until eval "$2" >/dev/null 2>&1; do
        (($(date +%s%N) < end)) || return 1
        sleep 0.1
    done
}
# check "what" 'condition' [seconds]
check() { if wait_for "${3:-4}" "$2"; then pass "$1"; else fail "$1"; fi; }
state() { "$F" state; }
# evdev codes, held with "+": Super 125, Shift 42.
key() { "$F" test key "$1"; }
# Only ever run with &: $! is then the program itself.
app() { exec env -u LD_LIBRARY_PATH -u QT_PLUGIN_PATH GDK_BACKEND=wayland "$@"; }
idof() { state | grep -- "$1" | head -1 | sed 's/.*\[\([0-9]*\)\].*/\1/'; }
size() { rm -f "$W/shot.png"; "$F" screenshot "$W/shot.png" "$@" >/dev/null && file -b "$W/shot.png" | grep -o '[0-9]* x [0-9]*'; }
# Writes forge.toml from stdin and waits until the bridge has read it.
config() {
    local n
    n=$(grep -c "config reloaded" "$W/forge-kwin.log")
    cat >"$CFG.new"
    cmp -s "$CFG.new" "$CFG" && return 0
    mv "$CFG.new" "$CFG"
    wait_for 4 "(( \$(grep -c 'config reloaded' '$W/forge-kwin.log') > $n ))"
}
