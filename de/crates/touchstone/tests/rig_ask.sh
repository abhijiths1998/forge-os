#!/usr/bin/env bash
# The real shell's permission question on the real compositor, in the headless
# rig (see rig.sh): a key held from before, keys that answer, and the lock.
# Run it through the sandbox wrapper.
#
#   rig_ask.sh OUT.png        (also writes OUT-question.png)
#
# Needs a debug build of hearth-comp, hearth-daemon, hearthctl and the
# rig_broker and rig_ask examples, and a release build of the shell.
set -eu
out=$(realpath -m "$1")
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
shell=$de/shell/build/linux/x64/release/bundle/hearth-shell
rig=$de/target/rig
mkdir -p "$rig/target"
ln -sfn "$debug" "$rig/target/release"

cat >"$rig/ask-hook.sh" <<'HOOK'
set -u
"$EXAMPLES/rig_broker" "gate=$EXAMPLES/rig_ask" "gate=$COMP" "prompter=$SHELL_BIN" >"$RIG/broker.log" 2>&1 &
sleep 2
ask() { "$EXAMPLES/rig_ask" "$1" >"$RIG/$1.answer" 2>&1 & }
said() { cat "$RIG/$1.answer"; }
key() { hearthctl test key "$1" >/dev/null; }

# Space goes down before the question and up after it: nothing happens.
hearthctl test hold 57 >/dev/null
ask org.example.held
sleep 3
hearthctl test let-go 57 >/dev/null
sleep 1
echo "held=$(said org.example.held)"
hearthctl screenshot "$QUESTION" >/dev/null
# The control: the same keyboard, pressed afresh, answers. Esc is "no".
key 1
sleep 1
echo "escape=$(said org.example.held)"

# "Allow" is one Tab from "Don't allow".
ask org.example.allow
sleep 3
key 15
key 57
sleep 1
echo "allow=$(said org.example.allow)"

ask org.example.locked
sleep 3
hearthctl lock >/dev/null
sleep 2
echo "locked=$(said org.example.locked)"
HOOK

export CARGO_TARGET_DIR="$rig/target" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --env "HEARTH_SHELL_BIN=$shell" --wait 4 \
    --hook "RIG='$rig' EXAMPLES='$debug/examples' COMP='$debug/hearth-comp' SHELL_BIN='$shell' QUESTION='${out%.png}-question.png' bash '$rig/ask-hook.sh'"
