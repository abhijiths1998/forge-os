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
# zenity, weston-simple-shm, grim, gst-launch-1.0, and GTK 4 for Python (the
# window that grows and opens a popup).
#
# The lock steps type a password, so they run only against the test build of
# the compositor, which has no PAM and takes "forge":
#   cargo build -p hearth-comp --features fake-auth
#   cp target/debug/hearth-comp /somewhere/ && cargo build -p hearth-comp
#   FAKE_COMP=/somewhere/hearth-comp rig_share.sh OUT.png
# With a compositor that could ask PAM they are left out: a wrong try there
# counts against the real account (faillock).
set -eu
out=$(realpath -m "$1")
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
rig=$de/target/rig
# A copy of the compositor of its own: a build in the same tree may replace the
# one in $debug at any moment, between the check below and the run.
bin=$rig/share
mkdir -p "$bin/release"
ln -sfn "$debug/hearth-daemon" "$bin/release/hearth-daemon"
ln -sfn "$debug/hearthctl" "$bin/release/hearthctl"
rm -f "$bin/release/hearth-comp"
cp "${FAKE_COMP:-$debug/hearth-comp}" "$bin/release/hearth-comp"
lock=yes
if grep -q pam_start "$bin/release/hearth-comp"; then lock=; fi

# A window that does as it is told, by the files put beside it: "popup" opens a
# popup inside it, "blue" turns it from green to blue, "red" then to red.
cat >"$rig/grows.py" <<'PY'
import os, sys, gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, GLib, Gtk

win = Gtk.Window(title="GROWS", resizable=True)
win.set_default_size(400, 260)
win.add_css_class("green")
css = Gtk.CssProvider()
css.load_from_string("window.green{background:#0f0;} window.blue{background:#00f;} window.red{background:#f00;} popover contents{background:#f0f;}")
Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, 800)
box = Gtk.Box(halign=Gtk.Align.CENTER, valign=Gtk.Align.CENTER)
win.set_child(box)
pop = Gtk.Popover(autohide=False, has_arrow=False)
pop.set_child(Gtk.Label(label="POPUP", width_request=160, height_request=60))
pop.set_parent(box)
done = set()

def look():
    for word, do in (("popup", pop.popup), ("blue", lambda: (win.remove_css_class("green"), win.add_css_class("blue"))),
                     ("red", lambda: (win.remove_css_class("blue"), win.remove_css_class("green"), win.add_css_class("red")))):
        if word not in done and os.path.exists(os.path.join(sys.argv[1], "grows." + word)):
            done.add(word)
            do()
    return True

GLib.timeout_add(100, look)
win.present()
GLib.MainLoop().run()
PY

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
source_of() { pw-dump "$node" | jq -r 'map(select(.info.props["media.class"] == "Video/Source"))[0].info.props["object.serial"]'; }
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
rm -f "$RIG/grows.popup" "$RIG/grows.blue" "$RIG/grows.red"
python3 "$RIG/grows.py" "$RIG" >"$RIG/grows.log" 2>&1 &
grows=$!
sleep 3
share grows GROWS
sleep 1
# One consumer stays, and saves each picture it gets as raw pixels: what it
# saved last is what it sees now.
kept=$RIG/grows-frames
mkdir -p "$kept"
find "$kept" -type f -delete
timeout 60 gst-launch-1.0 -v pipewiresrc target-object="$(source_of)" always-copy=true ! queue ! videoconvert ! video/x-raw,format=RGBx ! multifilesink location="$kept/%05d.raw" >"$RIG/gst-grows.log" 2>&1 &
consumer=$!
sleep 3
kept_count() { ls "$kept" | wc -l; }
# The size the compositor drew last, and the colour near the bottom left corner
# and left of the middle in the consumer's last picture.
picture() {
    size=$(sed -n 's/.*shared frame \([0-9]*x[0-9]*\).*/\1/p' "$log" | tail -1)
    w=${size%x*} h=${size#*x}
    last=$kept/$(ls "$kept" | tail -1)
    at() { od -An -tx1 -j $((($2 * w + $1) * 4)) -N3 "$last" | tr -d ' \n'; }
    popup=$(perl -0777 -ne 'print scalar grep { substr($_, 0, 3) eq "\xff\x00\xff" } unpack "(a4)*", $_' "$last")
    echo "$size, $(($(stat -c %s "$last") / 4)) pixels, corner #$(at 20 $((h - 20))), $popup of the popup's colour"
}
echo "grows, as shared: $(picture)"
touch "$RIG/grows.popup"
sleep 2
echo "with a popup: $(picture)"
# The size of the newest picture the consumer holds, and whether it has moved
# from `$1`: a new size is agreed with it first, so it is given some seconds.
held() { stat -c %s "$kept/$(ls "$kept" | tail -1)"; }
moved_from() {
    for _ in $(seq 20); do
        [ "$(held)" != "$1" ] && { echo yes; return; }
        sleep 0.5
    done
    echo NO
}
# The user's own way of resizing it.
resize() { hearthctl maximize "$(hearthctl state | sed -n '/GROWS/s/^[^0-9]*\([0-9]*\).*/\1/p' | head -1)" >/dev/null; sleep 2; }
resizes=0 stale=0
for _ in 1 2 3 4 5 6; do
    was=$(held)
    resize
    resizes=$((resizes + 1))
    [ "$(moved_from "$was")" = yes ] || stale=$((stale + 1))
done
echo "resized $resizes times; the consumer stayed on the old picture after $stale"
was=$(held)
resize
echo "maximised: caught up $(moved_from "$was"), $(picture)"
if [ -n "$LOCK" ]; then
hearthctl lock
sleep 2
a=$(frames); n=$(kept_count)
touch "$RIG/grows.blue"
sleep 4
# Blue was only ever on screen behind the lock. Looked for on the 50th row.
blue() {
    w=$(sed -n 's/.*shared frame \([0-9]*\)x.*/\1/p' "$log" | tail -1)
    for f in $(ls "$kept" | tail -n +$((n + 1))); do od -An -tx1 -j $((w * 200)) -N3 "$kept/$f" | tr -d ' \n'; echo; done | grep -c '^0000ff'
}
echo "pictures with the change made while locked: $(blue)"
echo "locked, and the window changed: $(($(frames) - a)) frames drawn, $(($(kept_count) - n)) more for the consumer"
rm -f "${OUT%.png}-locked.png"
frame "${OUT%.png}-locked.png" >/dev/null
echo "a new consumer while locked got $(stat -c %s "${OUT%.png}-locked.png" 2>/dev/null || echo 0) bytes"
unlock() { for key in 33 24 19 34 18 28; do hearthctl test key $key >/dev/null; done; sleep 3; }
unlock
echo "unlocked: $(($(frames) - a)) frames drawn, $(($(kept_count) - n)) more for the consumer"
echo "after unlocking the maximised window: $(picture)"
# And a window that changes size behind the lock, for certain.
hearthctl lock
sleep 2
n=$(kept_count)
was=$(held)
resize
echo "resized while locked: $(($(kept_count) - n)) more pictures for the consumer"
unlock
echo "after unlocking: caught up $(moved_from "$was"), $(picture)"
was=$(held)
resize
echo "resized again: caught up $(moved_from "$was"), $(picture)"
else
    echo "lock: not tried (this compositor would ask PAM)"
fi
echo "the staying consumer negotiated widths: $(grep -o 'width=(int)[0-9]*' "$RIG/gst-grows.log" | sort -u | tr '\n' ' ')"
touch "$RIG/grows.red"
sleep 3
echo "and after one more change: $(picture)"
echo "session objects still there: $(gdbus introspect --session --dest $N --object-path $O/session/1_1/grows 2>&1 | grep -c 'impl.portal.Session')"
hearthctl state | grep GROWS
kill $consumer 2>/dev/null
gdbus call --session --dest $N --object-path $O/session/1_1/grows --method org.freedesktop.impl.portal.Session.Close >/dev/null
kill $grows 2>/dev/null

share screen nested
sleep 2
frame "${OUT%.png}-screen.png"
echo "a whole screen: $(stat -c %s "${OUT%.png}-screen.png") bytes of picture"
grep -iE "error|warn" "$RIG/xdpw.log" | head -5
grep -iE "warn|error" "$log" | grep -iv "client communication" | head -5
tail -3 "$RIG/portal.log"
HOOK

export CARGO_TARGET_DIR="$bin" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --env "RUST_LOG=hearth_comp::window_capture=debug,hearth_comp=info,warn" --env FORGE_TEST_INPUT=1 --wait 4 \
    --hook "RIG='$rig' OUT='$out' EXAMPLES='$debug/examples' COMP='$bin/release/hearth-comp' LOCK='$lock' PORTAL='$debug/hearth-portal' bash '$rig/share-hook.sh'"
