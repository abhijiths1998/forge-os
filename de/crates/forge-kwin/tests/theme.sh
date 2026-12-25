#!/usr/bin/env bash
# The theme everywhere, live, on a real KWin with the shell, the daemon, Forge
# Terminal, a GTK 3 app and a Qt app running: theme.json is switched and every
# place must follow within a second. Run through tools/theme-e2e.sh.
set -u
here=$(cd "$(dirname "$0")" && pwd)
D=$(cd "$here/../../.." && pwd)
F=${FORGECTL:-$D/target/release/forgectl}
W=${FORGE_NESTED_DIR:?run me through tools/theme-e2e.sh}
TERMINAL=${TERMINAL_APP:?the built forge-terminal}
QT_PROBE=${QT_PROBE:?the built qt_probe}
SHOTS=${FORGE_SHOTS:-$W}
SYNC=${FORGE_THEME_SYNC:?}
failed=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; }
ms() { echo $((($(date +%s%N) - $1) / 1000000)); }
# wait_for seconds 'condition'
wait_for() {
    local end=$(($(date +%s%N) + $1 * 1000000000))
    until eval "$2" >/dev/null 2>&1; do
        (($(date +%s%N) < end)) || return 1
        sleep 0.05
    done
}
app() { env -u LD_LIBRARY_PATH -u QT_PLUGIN_PATH "$@"; }
idof() { "$F" state | grep -i "$1" | head -1 | sed 's/.*\[\([0-9]*\)\].*/\1/'; }

set_theme() { # dark accent terminalOpacity
    printf '{"dark": %s, "accent": "%s", "cornerRadius": 14, "terminalOpacity": %s, "terminalPalette": "accent"}\n' \
        "$1" "$2" "$3" >"$XDG_CONFIG_HOME/forge/theme.json.new"
    mv "$XDG_CONFIG_HOME/forge/theme.json.new" "$XDG_CONFIG_HOME/forge/theme.json"
}

# Portal and other bus-started services need to know the display.
dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP XDG_CONFIG_HOME XDG_DATA_HOME XDG_RUNTIME_DIR

wait_for 20 'grep -q . "$W/wallpaper.pid" && "$F" screenshot "$W/s.png"' || fail "session up"
"$SYNC" --session >"$W/sync.log" 2>&1
timeout 8 busctl --user call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop \
    org.freedesktop.portal.Settings ReadOne ss org.freedesktop.appearance color-scheme >/dev/null 2>&1

# The terminal shows a block in each theme's ANSI blue (opaque cells).
block='clear; for i in $(seq 12); do printf "\033[44m%60s\033[0m\n" ""; done; sleep 600'
app GDK_BACKEND=wayland "$TERMINAL" -e sh -c "$block" >"$W/terminal.log" 2>&1 &
app GDK_BACKEND=wayland python3 -I "$here/theme/gtk3_probe.py" "$W/gtk3.txt" >"$W/gtk3.log" 2>&1 &
app QT_QPA_PLATFORM=wayland QT_QPA_PLATFORMTHEME="${QT_PROBE_THEME:-gtk3}" QT_WAYLAND_DISABLE_WINDOWDECORATION=1 \
    "$QT_PROBE" "$W/qt.txt" >"$W/qt.log" 2>&1 &
wait_for 15 '[[ -n $(idof org.forgeos.terminal) && -n $(idof "GTK3 probe") && -n $(idof "Qt probe") ]] && [[ -s $W/gtk3.txt && -s $W/qt.txt ]]' ||
    { fail "the apps opened"; "$F" state; }
term=$(idof org.forgeos.terminal) gtk=$(idof "GTK3 probe") qt=$(idof "Qt probe")
"$F" focus "$term"; "$F" snap left
"$F" focus "$gtk"; "$F" snap right

# A wallpaper with hard edges, so showing it and blurring it can be measured.
python3 -I - "$W/checks.png" <<'PY'
import sys
from PIL import Image, ImageDraw
img = Image.new("RGB", (1600, 900), (40, 44, 60))
d = ImageDraw.Draw(img)
for y in range(0, 900, 24):
    for x in range(0, 1600, 24):
        if (x // 24 + y // 24) % 2:
            d.rectangle([x, y, x + 23, y + 23], fill=(230, 170, 60))
img.save(sys.argv[1])
PY
"$F" wallpaper set "$W/checks.png" >"$W/wp.log" 2>&1
for w in $gtk $qt; do "$F" focus "$w"; "$F" minimize; done
"$F" focus "$term"
sleep 0.8
"$F" screenshot "$W/wp.png" >/dev/null
px=$(python3 -I "$here/theme/pixels.py" "$W/wp.png" '#E6AA3C')
if ((px > 20000)); then pass "SetWallpaper shows the picture ($px px of it)"; else fail "wallpaper not shown ($px px)"; cat "$W/wp.log"; fi
# Behind the panel and the translucent terminal it's smeared: no hard edges.
edges() { python3 -I "$here/theme/edges.py" "$W/wp.png" "$@"; }
bare=$(edges 900 500 300 300) panel=$(edges 600 4 400 28) term_glass=$(edges 100 500 500 300)
if ((panel * 5 < bare)); then pass "the panel blurs what's behind (edges $panel, bare $bare)"; else fail "no blur behind the panel (edges $panel, bare $bare)"; fi
if ((term_glass * 5 < bare)); then pass "the terminal blurs what's behind (edges $term_glass)"; else fail "no blur behind the terminal (edges $term_glass, bare $bare)"; fi
for w in $gtk $qt; do "$F" focus "$w"; done
"$F" focus "$gtk"; "$F" snap right

n=0
set_theme true '#E0A030' 100
wait_for 3 '"$SYNC" --check'
for theme in "true #7F8EF5 a" "false #E5484D b" "true #30A46C c" "false #7F8EF5 d"; do
    read -r dark accent name <<<"$theme"
    n=$((n + 1))
    mode=light; [[ $dark == true ]] && mode=dark
    label="$mode $accent"
    start=$(date +%s%N)
    set_theme "$dark" "$accent" 100
    ok=
    while (($(ms "$start") < 4000)); do
        at=$(ms "$start")
        if "$SYNC" --check >"$W/check.txt" 2>&1; then ok=$at; break; fi
        sleep 0.05
    done
    if [[ -n $ok ]] && ((ok <= 1000)); then pass "$label: --check passes ${ok} ms after the change"
    else fail "$label: --check after ${ok:-never} ms"; grep -v '^OK' "$W/check.txt"; fi
    cp "$W/check.txt" "$W/check-$name.txt"

    want=$(python3 -I - "$SYNC" "$dark" "$accent" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("s", sys.argv[1])
s = importlib.util.module_from_spec(importlib.util.spec_from_loader("s", loader))
loader.exec_module(s)
t = {"dark": sys.argv[2] == "true", "accent": sys.argv[3]}
p, term = s.palette(t), s.terminal_palette(t["accent"], t["dark"])
print(p["window"], s.mix(p["header"], t["accent"], 0.20), term["ansi"][4])
PY
)
    read -r window bar blue <<<"$want"
    if wait_for 3 "[[ \$(cat '$W/gtk3.txt') == '$accent $window' ]]"; then pass "$label: the running GTK 3 app has the colours"
    else fail "$label: GTK 3 app has $(cat "$W/gtk3.txt"), want $accent $window"; fi
    if wait_for 3 "grep -qi '^$accent' '$W/qt.txt'"; then pass "$label: the running Qt app has the accent ($(cat "$W/qt.txt"))"
    else fail "$label: Qt app has $(cat "$W/qt.txt"), want $accent $window"; fi

    sleep 0.3
    for w in gtk qt term; do
        id=${!w}
        "$F" focus "$id"
        sleep 0.35
        "$F" screenshot "$W/$name-$w.png" --window "$id" >/dev/null
        if [[ $w != term ]]; then
            px=$(python3 -I "$here/theme/pixels.py" "$W/$name-$w.png" "$bar" 40)
            if ((px > 2000)); then pass "$label: $w title bar is $bar ($px px)"; else fail "$label: $w title bar isn't $bar ($px px)"; fi
        else
            px=$(python3 -I "$here/theme/pixels.py" "$W/$name-$w.png" "$blue")
            if ((px > 5000)); then pass "$label: terminal shows its blue $blue ($px px)"; else fail "$label: terminal blue $blue ($px px)"; fi
        fi
    done
    "$F" focus "$term"
    sleep 0.35
    "$F" screenshot "$W/$name-idle.png" --window "$gtk" >/dev/null
    px=$(python3 -I "$here/theme/pixels.py" "$W/$name-idle.png" "$window")
    if ((px > 100000)); then pass "$label: the unfocused GTK 3 window is $window"; else fail "$label: GTK 3 window body isn't $window ($px px)"; fi
    "$F" screenshot "$W/$name-screen.png" >/dev/null
    px=$(python3 -I "$here/theme/pixels.py" "$W/$name-screen.png" "$accent" 44)
    if ((px > 20)); then pass "$label: the panel shows the accent ($px px)"; else fail "$label: no $accent in the panel ($px px)"; fi
done

# The screenshots to look at: translucent terminal over the wallpaper.
picture() { # name dark accent
    set_theme "$2" "$3" 45
    wait_for 3 '"$SYNC" --check'
    sleep 0.8
    "$F" screenshot "$SHOTS/unit2-$1.png" >/dev/null && echo "shot $SHOTS/unit2-$1.png"
}
"$F" focus "$term"
picture a true '#7F8EF5'
picture b false '#E5484D'
"$F" focus "$gtk"; "$F" minimize; "$F" focus "$qt"; "$F" minimize; "$F" focus "$term"
picture c true '#30A46C'

# What it costs.
pss() { awk '/^Pss:/{printf "%.1f MB", $2/1024}' "/proc/$1/smaps_rollup"; }
wall=$(<"$W/wallpaper.pid")
ticks() { awk '{print $14+$15}' "/proc/$1/stat"; }
kwin=$(pgrep -P "$(<"$W/wrapper.pid")" -x kwin_wayland)
t0=$(ticks "$wall"); sleep 5; t1=$(ticks "$wall")
echo "MEASURE wallpaper PSS $(pss "$wall"), $((t1 - t0)) CPU ticks in 5 s; KWin PSS $(pss "$kwin")"
exit $failed
