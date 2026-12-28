#!/usr/bin/env bash
# Does the shell freeze or crash when its views are resized under load? Puts the
# permission question up and takes it away CYCLES times while dock and panel move,
# on a test desktop (tools/shot.sh). Rerun after every Flutter upgrade.
#
#   ~/.local/share/forge-sandbox/safe tools/churn.sh [CYCLES] [HOGS]
#                                      default 900 cycles, 6 busy processes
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

stub="for i in \$(seq $hogs); do timeout $((limit + 30)) sh -c 'while :; do :; done' & done
exec '$broker' '$shell' wait:6 churn:$cycles ask:org.example.slides:camera"
hook="W=\$(dirname \"\$HOME\"); end=\$((SECONDS + $limit)); alive=yes
running() { for p in /proc/[0-9]*; do
    [[ \$(cat \$p/comm 2>/dev/null) == hearth-shell ]] && grep -qzxF \"FORGE_SHOT_ID=\$W\" \$p/environ 2>/dev/null && return 0
done; return 1; }
hearthctl test pointer 560 728 || exit 1 # without input nothing moves
while ((SECONDS < end)) && ! grep -qx 'churned $cycles' \"\$W/stub.log\"; do
    for x in 560 640 720 800; do hearthctl test pointer \$x 728; sleep 0.1; done
    hearthctl test pointer 680 30; hearthctl test key 115; sleep 0.1; hearthctl test key 114
    running || { alive=no; break; }
done
sleep 8
cp \"\$W/shell.log\" \"\$W/stub.log\" '$out'/
echo \"alive=\$alive\" >'$out/result.log'"

"$D/tools/shot.sh" --out "$out/after.png" --size 1366x768 --wait 2 --env FORGE_TEST_INPUT=1 \
    --env "HEARTH_SHELL_BIN=$shell" --stub "$stub" --hook "$hook" >"$out/run.log" 2>&1
status=$?
((status == 0)) && [[ -f $out/result.log ]] || { echo "churn.sh: the run failed, see $out/run.log" >&2; exit 2; }
hangs=$(grep -c "starts over" "$out/shell.log")
done_=$(sed -n 's/^churned //p' "$out/stub.log" | tail -1)
alive=$(sed -n 's/^alive=//p' "$out/result.log")
odd=$(grep -c "not laid out as expected" "$out/shell.log")
echo "cycles=${done_:-0}/$cycles hangs=$hangs alive=$alive layout_warnings=$odd"
echo "The question should be up in $out/after.png: look."
((hangs == 0 && odd == 0 && ${done_:-0} == cycles)) && [[ $alive == yes ]]
