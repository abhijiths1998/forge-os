#!/usr/bin/env bash
# pad.sh [game...]: plays each built game from its title to "Quit game" on a
# virtual pad (no window, no sound, no real devices), and checks that the pad
# opened the menu, that unplugging paused the game, and that Quit ended it.
# Pictures go to OUT (default games/build/pad/<game>/).
set -u
G=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$G/build/pad}
dir_of() {
    case $1 in
    relic-runner | ember-isle | nova-lancer | deep-delve) echo "$G/vintage/$1" ;;
    *) echo "$G/$1" ;;
    esac
}
games=("$@")
((${#games[@]})) || games=(port-calder hardlight bramble-bound orbit-golf prism-smash lumen-drift
    relic-runner ember-isle nova-lancer deep-delve rift-ring apex-loop quarter-turn lantern-watch pulse-lanes rimfall
    oak-gambit quiet-deal brass-tilt night-parcel twin-wicks)
fail=0
for g in "${games[@]}"; do
    d=$OUT/$g
    rm -rf "$d"
    mkdir -p "$d/data"
    cat >"$d/script" <<S
w 20
plug
w 60
say title
shot $d/1-title.bmp
tap back
w 10
say title-menu
shot $d/2-title-menu.bmp
tap b
w 10
tap a
w 100
tap a
w 150
say playing
axis leftx 80
w 40
axis leftx 0
shot $d/3-play.bmp
tap start
w 10
say paused
shot $d/4-pause.bmp
tap b
w 20
say resumed
unplug
w 20
say unplugged
plug
w 20
say replugged
tap b
w 20
say back-in-play
tap start
w 10
tap dpup
w 5
tap a
w 120
say STILL-RUNNING
S
    env SDL_VIDEODRIVER=offscreen SDL_AUDIODRIVER=dummy LIBGL_ALWAYS_SOFTWARE=1 XDG_DATA_HOME="$d/data" \
        SDL_JOYSTICK_HIDAPI=0 FORGE_PADSCRIPT="$d/script" FORGE_PADSIZE=${FORGE_PADSIZE:-320x200} \
        timeout 900 "$(dir_of "$g")/$g" >"$d/log" 2>&1
    status=$?
    want=("title (pads 1, menu 0)" "title-menu (pads 1, menu 1)" "playing (pads 1, menu 0)" "paused (pads 1, menu 1)"
        "resumed (pads 1, menu 0)" "unplugged (pads 0, menu 1)" "replugged (pads 1, menu 1)" "back-in-play (pads 1, menu 0)")
    bad=()
    for w in "${want[@]}"; do grep -qF "padscript: $w" "$d/log" || bad+=("$w"); done
    grep -q STILL-RUNNING "$d/log" && bad+=("Quit game did not quit")
    ((status)) && bad+=("exit status $status")
    if ((${#bad[@]})); then
        fail=1
        printf 'FAIL %s:' "$g"
        printf ' [%s]' "${bad[@]}"
        printf '\n'
    else
        echo "ok   $g"
    fi
done
exit $fail
