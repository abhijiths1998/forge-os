#!/usr/bin/env bash
# Tiling, window_rules and region screenshots on a real KWin. Run through
# tools/kwin-e2e.sh.
set -u
. "$(dirname "$0")/lib.sh"
probe() { app python3 -I "$D/crates/forge-kwin/tests/session/inhibit_probe.py" --plain >>"$W/probe.log" 2>&1 & }
terms() { state | grep -c 'org.forgeos.terminal'; }
ids() { state | grep 'org.forgeos.terminal' | sed 's/.*\[\([0-9]*\)\].*/\1/' | sort -n; }
is() { [[ $(size --window "$1") == "$2" ]]; }

: >"$W/events"
"$F" watch comp >"$W/events" 2>&1 &
watcher=$!
for n in 1 2 3; do
    app "$TERMINAL" >>"$W/terminal.log" 2>&1 &
    wait_for 8 "(( \$(terms) == $n ))" || fail "terminal $n opened"
done
read -r a b c <<<"$(ids | tr '\n' ' ')"
sleep 0.3
before=$(size --window "$a")

"$F" tiling
check "tiling: the oldest window is master (master_ratio, gaps)" 'is $a "866 x 884"'
check "tiling: the others share the stack" 'is $b "710 x 438" && is $c "710 x 438"'
check "the workspace says it is tiled" 'grep "^Workspaces" "$W/events" | tail -1 | grep -q "tiling: true"'
"$F" close "$c"
check "a closed window's place is taken" 'is $b "710 x 884"'
"$F" focus "$b"; "$F" minimize
check "a minimised one too" 'is $a "1584 x 884"'
"$F" focus "$b"
check "and back" 'is $a "866 x 884"'
"$F" move-to 2 "$b"
check "moved away: the rest refills" 'is $a "1584 x 884"'
"$F" move-to 1 "$b"
wait_for 3 'is $a "866 x 884"'
key 125+17
check "Super+W untiles, sizes restored ($before)" 'is $a "$before"'
printf '[appearance]\ngaps=20\n[workspaces]\ntiled=[1]\nmaster_ratio=0.5\n' | config
check "[workspaces] tiled, ratio and gap from forge.toml" 'is $a "770 x 860"' 8

# window_rules
printf '[workspaces]\ntiled=[]\n[[window_rules]]\napp_id="org.forgeos.Inhibit*"\nworkspace=3\nsize=[500, 300]\ncenter=true\n' | config
probe; p=$!
check "window_rules: workspace" 'state | grep "Inhibit probe" | grep -q " ws3 "' 8
"$F" workspace 3
sleep 0.4
"$F" screenshot "$W/rule.png" --window "$(idof "Inhibit probe")" >/dev/null
check "window_rules: size (plus the title bar): $(file -b "$W/rule.png" | cut -c17-30)" 'file -b "$W/rule.png" | grep -Eq "data, 500 x (300|3[2-6][0-9]),"' 1
kill "$p"
"$F" workspace 1
printf '[workspaces]\ntiled=[1]\n[[window_rules]]\napp_id=""\ntitle_contains="Inhibit"\nfloat=true\n' | config
wait_for 4 'is $a "866 x 884"'
probe; p=$!
wait_for 8 '[[ -n $(idof "Inhibit probe") ]]'
sleep 0.8
check "window_rules: float stays out of the layout" 'is $a "866 x 884"' 2
kill "$p"
printf '# defaults\n' | config

# Region screenshot: slurp, dragged with the pointer.
shots() { find "$HOME/Pictures/Screenshots" -name '*.png' 2>/dev/null | wc -l; }
"$F" workspace 4
key 125+42+31
check "Super+Shift+S starts the region picker" 'pgrep -x slurp >/dev/null'
sleep 0.5
"$F" test pointer 100 100
"$F" test button press
"$F" test pointer 250 180
"$F" test pointer 400 300
"$F" test button release
check "the picked region is saved as a PNG" '(( $(shots) == 1 )) && file -b "$HOME"/Pictures/Screenshots/*.png | grep -Eq "30[01] x 20[01]"'
key 125+42+31
wait_for 3 'pgrep -x slurp >/dev/null'
sleep 0.3
key 1
check "Escape cancels, no file" '! pgrep -x slurp >/dev/null && (( $(shots) == 1 ))'

kill "$watcher" 2>/dev/null
exit $failed
