#!/usr/bin/env bash
# Does the shell freeze or crash when its views are resized under load? Puts the
# permission question up and takes it away CYCLES times while dock and panel move,
# on a test desktop (tools/shot.sh). Rerun after every Flutter upgrade.
#
#   ~/.local/share/forge-sandbox/safe tools/churn.sh [CYCLES] [HOGS]
#                                      default 900 cycles, 6 busy processes
#
# CHURN_SECOND=1280x720 adds a second screen at scale 1.5 and keeps making it
# the primary one and back, so the question moves between them. That screen is
# never drawn (hearth-comp's nested backend), and a screen can't be unplugged.
#
# First: cargo build --release, cargo build --release -p forge_bridge --examples,
# and flutter build linux --release in shell/.
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
cycles=${1:-900} hogs=${2:-6}
[[ $cycles =~ ^[0-9]+$ && $hogs =~ ^[0-9]+$ ]] || { sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2; }
cycles=$(((cycles + 49) / 50 * 50)) # the broker reports every 50th
shell="$D/shell/build/linux/x64/release/bundle/hearth-shell"
broker="${CARGO_TARGET_DIR:-$D/target}/release/examples/ask_broker"
[[ -x $broker ]] || { echo "churn.sh: $broker is missing" >&2; exit 2; }
out="$D/target/churn"
mkdir -p "$out"
# The sockets of the test desktop live under it, and their paths must be short.
export TMPDIR=/tmp
rm -f "$out"/{shell,stub,result}.log
limit=$((cycles / 2 + 90))

second=() flip=:
if [[ -n ${CHURN_SECOND:-} ]]; then
    {
        "${CARGO_TARGET_DIR:-$D/target}/release/hearthctl" config defaults | sed '/^outputs = \[\]$/d'
        printf '\n[[outputs]]\nname = "nested"\nprimary = true\n\n[[outputs]]\nname = "nested-2"\nscale = 1.5\nprimary = false\n'
    } >"$out/forge.toml"
    second=(--config "$out/forge.toml" --env "FORGE_TEST_SECOND_OUTPUT=$CHURN_SECOND")
    # Swaps which of the two is primary (true <-> false, on both).
    flip="((++n % 8)) || sed -i 's/^primary = true/primary = was/; s/^primary = false/primary = true/; s/^primary = was/primary = false/' \"\$W/config/forge/forge.toml\""
fi

stub="for i in \$(seq $hogs); do timeout $((limit + 30)) sh -c 'while :; do :; done' & done
exec '$broker' '$shell' wait:6 churn:$cycles ask:org.example.slides:camera"
hook="W=\$(dirname \"\$HOME\"); end=\$((SECONDS + $limit)); alive=yes
running() { for p in /proc/[0-9]*; do
    [[ \$(cat \$p/comm 2>/dev/null) == hearth-shell ]] && grep -qzxF \"FORGE_SHOT_ID=\$W\" \$p/environ 2>/dev/null && return 0
done; return 1; }
hearthctl test pointer 560 728 || exit 1 # without input nothing moves
n=0
while ((SECONDS < end)) && ! grep -qx 'churned $cycles' \"\$W/stub.log\"; do
    for x in 560 640 720 800; do hearthctl test pointer \$x 728; sleep 0.1; done
    hearthctl test pointer 680 30; hearthctl test key 115; sleep 0.1; hearthctl test key 114
    running || { alive=no; break; }
    $flip
done
# Ends on the drawn screen, whichever it was on.
! grep -m1 '^primary' \"\$W/config/forge/forge.toml\" 2>/dev/null | grep -q false || { n=7; $flip; }
sleep 8
cp \"\$W/shell.log\" \"\$W/stub.log\" \"\$W/comp.log\" \"\$W/config/forge/forge.toml\" '$out'/
hearthctl state >'$out/state.txt'
echo \"alive=\$alive\" >'$out/result.log'"

"$D/tools/shot.sh" --out "$out/after.png" --size 1366x768 --wait 2 ${second[@]+"${second[@]}"} --env FORGE_TEST_INPUT=1 \
    --env "HEARTH_SHELL_BIN=$shell" --stub "$stub" --hook "$hook" >"$out/run.log" 2>&1
status=$?
((status == 0)) && [[ -f $out/result.log ]] || { echo "churn.sh: the run failed, see $out/run.log" >&2; exit 2; }
hangs=$(grep -c "starts over: its main loop" "$out/shell.log") # not: a screen changed
done_=$(sed -n 's/^churned //p' "$out/stub.log" | tail -1)
alive=$(sed -n 's/^alive=//p' "$out/result.log")
odd=$(grep -c "not laid out as expected" "$out/shell.log")
# Views that never get their frame: the shell lives, with empty panels.
empty=$(grep -c "Timed out waiting for subsurface frame" "$out/shell.log")
echo "cycles=${done_:-0}/$cycles hangs=$hangs alive=$alive layout_warnings=$odd frames_missed=$empty"
echo "The question should be up in $out/after.png: look."
((hangs == 0 && odd == 0 && empty * 10 < cycles && ${done_:-0} == cycles)) && [[ $alive == yes ]]
