#!/usr/bin/env bash
# ForgeDE nested in the current desktop, for development. A test config
# (./nested.toml, created from the defaults) keeps your real forge.toml out
# of it; FORGE_TEST_INPUT lets hearthctl drive the pointer and keys.
set -eu
D=$(cd "$(dirname "$0")/.." && pwd)
run="${XDG_RUNTIME_DIR:-/tmp}/forge-nested"
mkdir -p "$run"
export FORGE_CONFIG="${FORGE_CONFIG:-$D/nested.toml}"
[[ -f $FORGE_CONFIG ]] || "$D/target/release/hearthctl" config defaults >"$FORGE_CONFIG"
FORGE_TEST_INPUT=1 "$D/target/release/hearth-comp" --nested >"$run/comp.log" 2>&1 &
comp=$!
for _ in $(seq 40); do grep -q 'IPC ' "$run/comp.log" 2>/dev/null && break; sleep 0.25; done
export FORGE_SOCK=$(grep -o 'IPC [^)]*' "$run/comp.log" | tail -1 | cut -d' ' -f2)
wl=$(grep -o 'ForgeDE on [^ ]*' "$run/comp.log" | tail -1 | cut -d' ' -f3)
# The nested daemon gets its own socket and leaves your session's
# notification server and forged alone.
export FORGE_DAEMON_SOCK="$run/daemon.sock"
"$D/target/release/hearth-daemon" --no-notifications --no-forged-compat --no-power-policy >"$run/daemon.log" 2>&1 &
WAYLAND_DISPLAY=$wl GDK_BACKEND=wayland "$D/shell/build/linux/x64/release/bundle/hearth-shell" >"$run/shell.log" 2>&1 &
echo "ForgeDE nested on $wl. In another terminal:"
echo "  export FORGE_SOCK=$FORGE_SOCK FORGE_DAEMON_SOCK=$FORGE_DAEMON_SOCK"
echo "  $D/target/release/hearthctl state"
echo "Logs in $run. Close the window to stop."
wait $comp
kill %2 %3 2>/dev/null || true
