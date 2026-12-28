#!/usr/bin/env bash
# desktop.sh game...: plays each game for a minute on a virtual pad inside the
# private headless desktop (de/tools/shot.sh, on the real GPU) and keeps
# pictures of the title, of play and of the menu in games/build/desktop/<game>/.
# Run it with the real input devices hidden (see README).
set -u
G=$(cd "$(dirname "$0")/.." && pwd)
for g in "$@"; do
    case $g in
    relic-runner | ember-isle | nova-lancer | deep-delve) bin=$G/vintage/$g/$g ;;
    *) bin=$G/$g/$g ;;
    esac
    d=$G/build/desktop/$g
    rm -rf "$d"
    mkdir -p "$d/data"
    {
        echo "w 30"; echo plug; echo "w 60"; echo "shot $d/title.bmp"
        echo "tap a"; echo "w 100"; echo "tap a"; echo "w 60"
        for i in $(seq 1 24); do
            x=$((i % 2 ? 90 : -90)); y=$((i % 4 < 2 ? 70 : -70))
            printf 'axis leftx %d\naxis lefty %d\naxis rightx %d\naxis righty %d\n' $x $((y / 2)) $y $x
            printf 'axis righttrigger 100\ntap a\nw 50\naxis leftx 0\naxis lefty 0\naxis righttrigger 0\n'
            printf 'tap dpright\ntap a\nw 50\ntap x\nw 30\n'
            ((i == 8)) && echo "shot $d/play1.bmp"
            ((i == 20)) && echo "shot $d/play2.bmp"
        done
        printf 'say played\ntap start\nw 20\nshot %s\nquit\n' "$d/menu.bmp"
    } >"$d/script"
    "$G/../de/tools/shot.sh" --out "$d/desktop.png" --wait 3 --hook \
        "SDL_AUDIODRIVER=dummy SDL_JOYSTICK_HIDAPI=0 XDG_DATA_HOME=$d/data FORGE_PADSCRIPT=$d/script timeout 400 $bin >$d/log 2>&1 & p=\$!; sleep 25; hearthctl screenshot $d/window.png >/dev/null; wait \$p" \
        >"$d/shot.log" 2>&1
    echo "$g: $(grep -c padscript "$d/log") $(ls "$d"/*.bmp 2>/dev/null | wc -l) pictures"
done
