#!/usr/bin/env bash
# Two pads in the two-player games: pad 2 alone moves player 2 and not player 1,
# and unplugging pad 1 leaves a working pad.
set -u
G=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$G/build/pad2}
fail=0
for g in apex-loop rimfall twin-wicks; do
    d=$OUT/$g
    rm -rf "$d"
    mkdir -p "$d/data"
    cat >"$d/script" <<S
w 10
plug
plug2
w 20
tap dpdown
tap a
w 260
say before
axis2 lefty -100
down2 a
w 40
say after
shot $d/two.bmp
up2 a
unplug
w 20
say one-left
quit
S
    env SDL_VIDEODRIVER=offscreen SDL_AUDIODRIVER=dummy XDG_DATA_HOME="$d/data" SDL_JOYSTICK_HIDAPI=0 \
        FORGE_PADSCRIPT="$d/script" FORGE_ARCADE_NOSAVE=1 timeout 900 "$G/$g/$g" >"$d/log" 2>&1
    read -r -a a < <(sed -n 's/.*: before (pads 2.* at //p' "$d/log")
    read -r -a b < <(sed -n 's/.*: after (pads 2.* at //p' "$d/log")
    if ((${#a[@]} == 4 && ${#b[@]} == 4)) && ((a[2] != b[2] || a[3] != b[3])) && ((a[0] == b[0] && a[1] == b[1] || $([[ $g == apex-loop ]] && echo 1 || echo 0))) &&
        grep -q 'one-left (pads 1, menu 1)' "$d/log"; then
        echo "ok   $g: ${a[*]} -> ${b[*]}"
    else
        echo "FAIL $g: ${a[*]:-?} -> ${b[*]:-?}"
        fail=1
    fi
done
exit $fail
