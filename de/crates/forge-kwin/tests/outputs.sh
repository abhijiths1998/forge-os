#!/usr/bin/env bash
# forge.toml's [[outputs]] on a real KWin with two virtual screens. Run
# through tools/kwin-e2e.sh.
set -u
. "$(dirname "$0")/lib.sh"
out() { state | grep "^output $1:"; }
count() { [[ $(state | grep -c '^output ') == "$1" ]]; }
only() { out "$1" && count 1; }

check "both screens at start, with their refresh rate" 'count 2 && out Virtual-0 | grep -q "1600x900@60Hz" && out Virtual-1 | grep -q "1600x900@60Hz"'
printf '[[outputs]]\nname="Virtual-0"\nenabled=false\n[[outputs]]\nname="Virtual-1"\nscale=1.25\nposition=[0, 0]\nprimary=true\nvrr=true\n' | config
check "enabled=false turns a screen off; scale, position, primary apply" 'only Virtual-1 | grep -q "at 0,0 scale 1.25 (primary)"' 8
# KWin (or anyone) turning it on again: the change is undone.
kscreen-doctor output.Virtual-0.enable >/dev/null 2>&1
sleep 0.5
check "a screen change is answered with forge.toml again" 'only Virtual-1' 8
kscreen-doctor output.Virtual-1.position.200,0 >/dev/null 2>&1
"$F" reload
check "ReloadConfig puts the position back" 'out Virtual-1 | grep -q "at 0,0 "' 8
printf '[[outputs]]\nname="Virtual-0"\nenabled=false\n[[outputs]]\nname="Virtual-1"\nenabled=false\n' | config
sleep 1
check "never zero screens: one stays on" 'count 1' 8
printf '[[outputs]]\nname="Virtual-0"\nposition=[0, 0]\n[[outputs]]\nname="Virtual-1"\nposition=[0, 900]\n' | config
check "enabled again, stacked" 'count 2 && out Virtual-1 | grep -q "at 0,900 " && out Virtual-0 | grep -q "at 0,0 "' 8
printf '[[outputs]]\nname="Virtual-1"\nprimary=true\n' | config
check "primary moves" 'out Virtual-1 | grep -q "(primary)"' 8

# The bridge starting applies it without being asked.
printf '[[outputs]]\nname="Virtual-0"\nenabled=false\n' | config
check "off again" 'only Virtual-1' 8
kill "$(<"$W/forge-kwin.pid")"
wait_for 3 '! "$F" state'
kscreen-doctor output.Virtual-0.enable >/dev/null 2>&1
"$D/target/release/forge-kwin" >>"$W/forge-kwin.log" 2>&1 &
check "applied at start" 'only Virtual-1' 10
exit $failed
