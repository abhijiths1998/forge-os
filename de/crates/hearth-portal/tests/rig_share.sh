#!/usr/bin/env bash
# Sharing one window for real, in the headless rig: hearth-comp, the broker,
# hearth-portal, the installed xdg-desktop-portal-wlr and a private PipeWire.
# The test is the portal calling, and the user picking. Run it through the
# sandbox wrapper.
#
#   rig_share.sh OUT.png      (writes OUT-*.png beside it)
#
# Needs a debug build of hearth-comp, hearth-daemon, hearthctl, hearth-portal
# and touchstone's rig_broker and rig_pick examples, a build of the shell,
# zenity, weston-simple-shm, grim and gst-launch-1.0.
set -eu
out=$(realpath -m "$1")
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
rig=$de/target/rig
mkdir -p "$rig/target"
ln -sfn "$debug" "$rig/target/release"

cat >"$rig/share-hook.sh" <<'HOOK'
set -u
W=$(dirname "$HOME")
log=$W/comp.log
"$EXAMPLES/rig_broker" "gate=$COMP" "gate=$PORTAL" "prompter=$EXAMPLES/rig_pick" >"$RIG/share-broker.log" 2>&1 &
# A sound and video server of its own, with no devices to find.
for d in pipewire wireplumber; do
    bwrap --die-with-parent --bind / / --dev /dev -- /usr/bin/$d >"$RIG/$d.log" 2>&1 &
    sleep 1
done
printf '[screencast]\nchooser_type=simple\nchooser_cmd=%s choose\n' "$PORTAL" >"$RIG/xdpw.conf"
"$PORTAL" >"$RIG/portal.log" 2>&1 &
/usr/lib/xdg-desktop-portal-wlr --config="$RIG/xdpw.conf" --loglevel=DEBUG >"$RIG/xdpw.log" 2>&1 &

zenity --info --title=SECRET --width=500 --text="<span size='xx-large' background='red'>SECRET SECRET SECRET</span>" >/dev/null 2>&1 &
sleep 1
zenity --question --title=SHARED --width=420 --text="<span size='xx-large' background='lime'>only this is shared</span>" >/dev/null 2>&1 &
shared=$!
sleep 1
weston-simple-shm >/dev/null 2>&1 &
moving=$!
sleep 1
# The window to share goes out of sight: the others stay here.
hearthctl workspace 2 >/dev/null
sleep 1

N=org.freedesktop.impl.portal.desktop.forge
O=/org/freedesktop/portal/desktop
I=org.freedesktop.impl.portal.ScreenCast
call() { gdbus call --session --dest $N --object-path $O --method "$I.$1" "${@:2}"; }
share() { # name, part of the title
    "$EXAMPLES/rig_pick" "$2" "$RIG" >"$RIG/pick-$1.log" 2>&1 &
    pick=$!
    sleep 1
    s=/org/freedesktop/portal/desktop/session/1_1/$1
    echo "create: $(call CreateSession $O/request/1_1/c$1 $s org.example.cast '{}')"
    echo "select: $(call SelectSources $O/request/1_1/s$1 $s org.example.cast "{'types': <uint32 3>}")"
    started=$(call Start $O/request/1_1/t$1 $s org.example.cast '' '{}')
    echo "start: $started"
    kill $pick 2>/dev/null
    cat "$RIG/pick-$1.log"
    node=$(sed -n 's/.*\[(uint32 \([0-9]*\),.*/\1/p; s/.*\[(\([0-9]*\), *{.*/\1/p' <<<"$started" | head -1)
}
source_of() { pw-dump "$node" | jq -r '.[0].info.props["object.serial"]'; }
# A consumer that stays, so that frames are asked for all along. It prints a
# line for each picture it gets.
consume() { # seconds, log
    exec timeout "$1" gst-launch-1.0 -v pipewiresrc target-object="$(source_of)" always-copy=true ! videoconvert ! fakesink silent=false sync=false enable-last-sample=false >"$2" 2>&1
}
got() { grep -c 'chain ' "$1"; }
frame() { # file: one picture from the stream
    timeout 8 gst-launch-1.0 -q pipewiresrc target-object="$(source_of)" num-buffers=1 ! videoconvert ! pngenc snapshot=true ! filesink location="$1" 2>&1 | tail -3
}
frames() { grep -c 'shared frame' "$log"; }

share still SHARED
sleep 2
consume 40 "$RIG/gst-still.log" &
consumer=$!
sleep 3
a=$(frames); sleep 5; b=$(frames)
echo "still window: $b frames drawn, $((b - a)) more in 5 s of nothing changing; the consumer got $(got "$RIG/gst-still.log")"
kill $consumer 2>/dev/null
sleep 1
sleep 1
frame "${OUT%.png}-shared.png"
echo "a new consumer of the still window got $(stat -c %s "${OUT%.png}-shared.png") bytes of picture"
echo "capture globals for another program: $(grim -T nothing /dev/null 2>&1 | head -1)"
# The window closes: the session must go with it.
kill $shared
sleep 2
echo "after closing: $(gdbus introspect --session --dest $N --object-path $O/session/1_1/still 2>&1 | grep -c 'impl.portal.Session') session objects left"

share moving simple-shm
sleep 2
consume 12 "$RIG/gst-moving.log" &
sleep 2
a=$(frames); sleep 2; b=$(frames)
echo "moving window on another workspace: $((b - a)) frames in 2 s; the consumer got $(got "$RIG/gst-moving.log")"
frame "${OUT%.png}-moving.png"
gdbus call --session --dest $N --object-path $O/session/1_1/moving --method org.freedesktop.impl.portal.Session.Close >/dev/null
sleep 2
a=$(frames); sleep 3; b=$(frames)
echo "after the app closes its session: $((b - a)) frames in 3 s"
kill $moving 2>/dev/null
share screen nested
sleep 2
frame "${OUT%.png}-screen.png"
echo "a whole screen: $(stat -c %s "${OUT%.png}-screen.png") bytes of picture"
grep -iE "error|warn" "$RIG/xdpw.log" | head -5
grep -iE "warn|error" "$log" | grep -iv "client communication" | head -5
tail -3 "$RIG/portal.log"
HOOK

export CARGO_TARGET_DIR="$rig/target" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --env "RUST_LOG=hearth_comp::window_capture=debug,hearth_comp=info,warn" --wait 4 \
    --hook "RIG='$rig' OUT='$out' EXAMPLES='$debug/examples' COMP='$debug/hearth-comp' PORTAL='$debug/hearth-portal' bash '$rig/share-hook.sh'"
