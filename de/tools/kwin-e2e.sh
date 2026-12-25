#!/usr/bin/env bash
# The session tests (crates/forge-kwin/tests/{session,outputs,features}.sh),
# side by side, each in its own private nested KWin with its own HOME. No real
# systemctl, system bus, password or screen is involved.
#   KWIN_ROOT=… TERMINAL_APP=…/forge-terminal tools/kwin-e2e.sh [name…]
set -eu
D=$(cd "$(dirname "$0")/.." && pwd)
W=${FORGE_NESTED_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/forge-e2e.XXXXXX")}
export TERMINAL=${TERMINAL_APP:?the built forge-terminal}
command -v slurp >/dev/null || { echo "kwin-e2e.sh: slurp is needed" >&2; exit 2; }

run() { # name [harness options]
    local name=$1 n=$W/$1
    shift
    mkdir -p "$n/home" "$n/bin"
    # What would sleep or ask for root: recorded, never done.
    printf '#!/bin/sh\necho "$* $(%s state 2>/dev/null | head -1)" >>"%s/systemctl.log"\n' \
        "$D/target/release/forgectl" "$n" >"$n/bin/systemctl"
    printf '#!/bin/sh\nexit 126\n' >"$n/bin/pkexec"
    chmod +x "$n/bin/"*
    local outputs=
    [[ $name != outputs ]] || outputs=2
    # A "system bus" of its own: none at all, or (session) a fake logind.
    local lib=/usr/lib system=unix:path=/nonexistent logind=
    [[ -z ${KWIN_ROOT:-} ]] || lib=$KWIN_ROOT/usr/lib
    if [[ $name == session ]]; then
        system=unix:path=$n/system-bus
        rm -f "$n/system-bus"
        dbus-daemon --session --nofork --nopidfile --address="$system" >"$n/system-bus.log" 2>&1 &
        local bus=$!
        for _ in $(seq 50); do [[ -S $n/system-bus ]] && break; sleep 0.1; done
        DBUS_SYSTEM_BUS_ADDRESS=$system python3 -I "$D/crates/forge-kwin/tests/session/fake_logind.py" >"$n/logind.log" 2>&1 &
        logind="$bus $!"
        # shellcheck disable=SC2064 # the PIDs as they are now
        trap "kill $logind 2>/dev/null" EXIT
        for _ in $(seq 50); do grep -q ready "$n/logind.log" && break; sleep 0.1; done
    fi
    env HOME="$n/home" PATH="$n/bin:$PATH" STUB_BIN="$n/bin" FORGE_NESTED_DIR="$n" FORGE_NESTED_OUTPUTS="$outputs" \
        KWIN_ROOT_PATTERN="$lib" DBUS_SYSTEM_BUS_ADDRESS="$system" \
        FORGE_TEST_INPUT=1 KWIN_WAYLAND_NO_PERMISSION_CHECKS=1 FORGE_NESTED_TIMEOUT="${FORGE_NESTED_TIMEOUT:-150}" \
        "$D/tools/nested-kwin.sh" "$@" bash "$D/crates/forge-kwin/tests/$name.sh" >"$n/result" 2>&1
}

names=("$@")
((${#names[@]})) || names=(session outputs features)
pids=()
for name in "${names[@]}"; do
    if [[ $name == session ]]; then run "$name" --lockscreen & else run "$name" & fi
    pids+=($!)
done
status=0
passed=0
failed=0
for i in "${!names[@]}"; do
    name=${names[$i]}
    wait "${pids[$i]}" || status=1
    echo "== $name (logs: $W/$name)"
    grep -E '^(PASS|FAIL)|^     ' "$W/$name/result" || tail -20 "$W/$name/result"
    passed=$((passed + $(grep -c '^PASS' "$W/$name/result" || true)))
    failed=$((failed + $(grep -c '^FAIL' "$W/$name/result" || true)))
done
echo "$passed passed, $failed failed"
exit $status
