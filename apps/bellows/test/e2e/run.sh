#!/usr/bin/env bash
# Bellows end to end, in the private headless desktop (de/tools/shot.sh): a
# clip becomes text in a focused window; other scripts; a focus change; the
# virtual keyboard from a sandbox; a locked session. Also the screenshots, in
# de/target/bellows/. Needs hearth-comp, hearth-daemon, hearthctl (release),
# hearth-shell and `flutter build linux --release` here. Run through the
# sandbox:  ~/.local/share/forge-sandbox/safe apps/bellows/test/e2e/run.sh
#
#   run.sh [typing|shots]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
app=$(cd "$here/../.." && pwd)
de=$(cd "$app/../../de" && pwd)
out=$de/target/bellows
work=$app/build/e2e
mkdir -p "$out" "$work/bin"
[ -x "$app/build/linux/x64/release/bundle/bellows" ] || { echo "build the app first" >&2; exit 1; }

# --- the helpers ---
# shellcheck disable=SC2046
gcc -O1 -o "$work/bin/target" "$here/target.c" $(pkg-config --cflags --libs gtk+-3.0)
xml=/usr/share/wayland-protocols/staging/security-context/security-context-v1.xml
wayland-scanner client-header "$xml" "$work/security-context-client.h"
wayland-scanner private-code "$xml" "$work/security-context.c"
# shellcheck disable=SC2046
gcc -O1 -I"$work" -o "$work/bin/sandboxed" "$here/sandboxed.c" "$work/security-context.c" $(pkg-config --cflags --libs wayland-client)
ln -sf "$app/build/linux/x64/release/bundle/bellows" "$work/bin/bellows"

say() { # voice rate text file
    espeak-ng -v "$1" -s "$2" -w "$work/raw.wav" "$3"
    ffmpeg -loglevel error -y -i "$work/raw.wav" -ar 16000 -ac 1 -c:a pcm_s16le -map_metadata -1 -fflags +bitexact "$4"
}
say en-us 150 "Please send the report on Friday, comma, thank you, full stop" "$work/en.wav"
ffmpeg -loglevel error -y -f lavfi -i anullsrc=r=16000:cl=mono -t 4 -c:a pcm_s16le -fflags +bitexact "$work/silence.wav"

# Stand-ins for whisper, for what a synthetic voice can't say.
cat >"$work/bin/whisper-unicode" <<'END'
#!/bin/sh
cat >/dev/null
cat <<'TEXT'
Héllo naïve café — ß € new line Привет, नमस्ते, 日本語 🎉 {ok} 'q' \ $HOME `id`
TEXT
END
printf '#!/bin/sh\ncat >/dev/null\nsleep 30\n' >"$work/bin/whisper-slow"
chmod +x "$work/bin/whisper-unicode" "$work/bin/whisper-slow"

# (the hooks run with an environment of their own)
run() { # hook-file picture mode [shot.sh options]
    local hook=$1 picture=$2 mode=$3
    shift 3
    TMPDIR=${E2E_TMPDIR:-/tmp} "$de/tools/shot.sh" "--$mode" --out "$out/$picture" --wait 4 \
        --env "RUST_LOG=hearth_comp=info,warn" "$@" --hook "E2E='$work' OUT='$out' MODE=$mode bash '$here/$hook'"
}
what=${1:-all}
if [ "$what" = all ] || [ "$what" = typing ]; then
    run typing.sh typing.png dark
fi
if [ "$what" = all ] || [ "$what" = shots ]; then
    for mode in dark light; do
        MODE=$mode run shots.sh "last-$mode.png" "$mode"
    done
fi
