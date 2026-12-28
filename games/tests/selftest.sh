#!/usr/bin/env bash
# selftest.sh: every built game's own --selftest, headless, with a throwaway
# XDG_DATA_HOME in games/build/self/<game>/.
set -u
G=$(cd "$(dirname "$0")/.." && pwd)
fail=0
for b in port-calder hardlight bramble-bound orbit-golf prism-smash lumen-drift \
    vintage/relic-runner vintage/ember-isle vintage/nova-lancer vintage/deep-delve \
    rift-ring apex-loop quarter-turn lantern-watch pulse-lanes rimfall oak-gambit quiet-deal brass-tilt night-parcel twin-wicks; do
    g=${b##*/}
    d=$G/build/self/$g
    mkdir -p "$d"
    SDL_VIDEODRIVER=offscreen SDL_AUDIODRIVER=dummy LIBGL_ALWAYS_SOFTWARE=1 XDG_DATA_HOME="$d" \
        timeout 900 "$G/$b/$g" --selftest "$d" >"$d/selftest.log" 2>&1
    r=$?
    echo "selftest $g exit $r"
    ((r)) && fail=1
done
exit $fail
