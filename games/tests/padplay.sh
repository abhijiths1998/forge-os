#!/usr/bin/env bash
# The board, card, pinball, stealth and co-op games really played by pad: each
# script presses the game's own buttons and checks what the game reports.
set -u
G=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$G/build/padplay}
fail=0
play() { # game, script lines, awk condition on the four reported numbers
    g=$1
    d=$OUT/$g
    rm -rf "$d"
    mkdir -p "$d/data"
    printf 'w 10\nplug\nw 20\ntap a\nw 100\n%b\nw 20\nsay after\nshot %s/play.bmp\nquit\n' "$2" "$d" >"$d/script"
    env SDL_VIDEODRIVER=offscreen SDL_AUDIODRIVER=dummy XDG_DATA_HOME="$d/data" SDL_JOYSTICK_HIDAPI=0 \
        FORGE_PADSCRIPT="$d/script" FORGE_ARCADE_NOSAVE=1 timeout 600 "$G/$g/$g" >"$d/log" 2>&1
    at=$(sed -n 's/.*: after (pads 1.*) state 1 mode 0 at //p' "$d/log")
    if [[ -n $at ]] && awk "{ exit !($3) }" <<<"$at"; then
        echo "ok   $g: $at"
    else
        echo "FAIL $g: ${at:-no report}"
        fail=1
    fi
}
# cursor, moves made: the king's pawn two squares on
play oak-gambit 'tap a\nw 8\ntap dpup\nw 8\ntap dpup\nw 8\ntap a\nw 20' '$2 >= 1'
# cursor, undo depth, cards left in the stock: draw once, move along
play quiet-deal 'tap y\nw 8\ntap dpright\nw 8' '$1 == 1 && $2 == 1 && $3 == 23'
# ball x, y, flipper, waiting: pull the plunger and let go, then hold a flipper
play brass-tilt 'down leftshoulder\ndown a\nw 60\nup a\nw 4' '$3 < 0 && $4 == 0 && $2 < 500'
# courier x, y, pebbles: walk right and throw one (starts at 60 60)
play night-parcel 'axis leftx 100\nw 30\naxis leftx 0\ntap a' '$1 > 90 && $3 == 2'
# both flames' tiles: the red one steps down
play twin-wicks 'tap dpdown' '$1 == 1 && $2 == 2 && $3 == 1 && $4 == 7'
exit $fail
