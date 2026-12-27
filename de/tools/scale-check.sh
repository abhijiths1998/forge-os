#!/usr/bin/env bash
# The shell must survive the screen changing scale or size under it. Changes
# both, live, in a private nested ForgeDE (tools/shot.sh), with and without a
# popup open, and after each change compares the picture with what a freshly
# started shell draws. Build first (just build).
#
#   tools/scale-check.sh [OUTDIR]     pictures go there (default target/scale)
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
F="${CARGO_TARGET_DIR:-$D/target}/release/hearthctl"
SHELL_BIN="$D/shell/build/linux/x64/release/bundle/hearth-shell"
O=$(realpath -m "${1:-$D/target/scale}")
mkdir -p "$O"
python3 -c 'import PIL' 2>/dev/null || { echo "scale-check: needs python-pillow" >&2; exit 1; }

"$D/tools/shot.sh" --keep --out "$O/start.png" >"$O/rig.txt" || exit 1
W=$(sed -n 's/.*--stop //p' "$O/rig.txt")
trap '"$D/tools/shot.sh" --stop "$W"' EXIT
eval "$(sed -n 's/^ *export /export /p' "$O/rig.txt")"
# Ours would be taken for one of the run's processes when it is stopped.
unset FORGE_SHOT_ID
toml="$W/config/forge/forge.toml"
# This script rewrites the config: only ever the run's own.
[[ -f $W/shot-run && -f $toml && $(realpath "$toml") == "$(realpath "$W")"/* ]] ||
    { echo "scale-check: $toml is not inside a shot.sh run" >&2; exit 1; }

shell_pids() {
    local p
    for p in $(pgrep -x hearth-shell); do
        grep -qzxF "FORGE_SHOT_ID=$W" "/proc/$p/environ" 2>/dev/null && echo "$p"
    done
}
# A freshly started shell, with the old one's environment.
fresh_shell() {
    local p env
    p=$(shell_pids | head -1)
    [[ -n $p ]] || return 1
    mapfile -d '' env <"/proc/$p/environ"
    kill "$p"
    sleep 0.5
    env -i "${env[@]}" setsid "$SHELL_BIN" </dev/null >>"$W/shell.log" 2>&1 &
    sleep 4
}
snap() {
    rm -f "$O/$1.png"
    "$F" screenshot "$O/$1.png" >/dev/null
    local i
    for ((i = 0; i < 100; i++)); do [[ -s $O/$1.png ]] && break; sleep 0.05; done
    sleep 0.4
}
scale() {
    python3 - "$toml" "$1" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
s = re.sub(r'(?ms)^\[\[outputs\]\]\n(?:(?!\[).*\n?)*', '', p.read_text())
s = re.sub(r'(?m)^outputs = \[\]\n', '', s)
p.write_text(s.rstrip('\n') + '\n\n[[outputs]]\nname = "nested"\nscale = %s\n' % sys.argv[2])
PY
    "$F" reload >/dev/null
}
size() { "$F" test size "$1" "$2" >/dev/null; }
quick_settings() { "$F" test key 125+30; sleep 1.5; }
escape() { "$F" test key 1; sleep 1; }

# The clock must not tick between a picture and the one it is compared with:
# one step takes under 25 s.
same_minute() { while ((10#$(date +%S) > 30)); do sleep 1; done; }
# The share of pixels that differ clearly.
differs() {
    python3 -I - "$O/$1.png" "$O/$2.png" <<'PY'
import sys
from PIL import Image, ImageChops
a, b = (Image.open(p).convert("RGB") for p in sys.argv[1:3])
if a.size != b.size:
    print("100.00")
else:
    d = ImageChops.difference(a, b).convert("L").point(lambda v: 255 if v > 24 else 0)
    print("%.2f" % (100 * d.histogram()[255] / (a.size[0] * a.size[1])))
PY
}

fails=0
check() { # name, what the live picture is compared with
    local d
    d=$(differs "$1" "$2")
    if python3 -c "import sys; sys.exit(0 if $d < 0.05 else 1)"; then
        echo "ok    $1: $d % differs from a fresh shell"
    else
        echo "FAIL  $1: $d % differs from a fresh shell ($O/$1.png, $O/$2.png)"
        fails=$((fails + 1))
    fi
}

n=0
step() { # popup|bare, command…
    local popup=$1 name
    shift
    n=$((n + 1))
    name="$n-$(echo "$*" | tr ' ' '-')-$popup"
    same_minute
    [[ $popup == popup ]] && quick_settings
    "$@"
    sleep 5
    if [[ -z $(shell_pids) ]]; then
        echo "FAIL  $name: hearth-shell is gone"
        fails=$((fails + 1))
        return
    fi
    snap "$name"
    # A popup opened now must work too.
    quick_settings
    snap "$name-qs"
    escape
    fresh_shell
    snap "$name-fresh"
    quick_settings
    snap "$name-fresh-qs"
    escape
    check "$name" "$name-fresh"
    check "$name-qs" "$name-fresh-qs"
}

step bare scale 1.25
step bare scale 1.0
step bare scale 1.5
step bare scale 2
step bare scale 1.0
step popup scale 1.25
step popup scale 1.0
step bare scale 1.5
step popup scale 2
step popup scale 1.0
step bare size 1600 900
step popup size 1920 1080

((fails == 0)) && echo "scale-check: all good" || echo "scale-check: $fails FAILED"
exit $((fails > 0))
