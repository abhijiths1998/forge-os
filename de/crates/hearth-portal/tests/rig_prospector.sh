#!/usr/bin/env bash
# A real browser engine sharing a window: Prospector (Qt WebEngine) calls
# getDisplayMedia on a local page, through the installed xdg-desktop-portal,
# our portal, broker and producer, in the headless rig with a throwaway HOME.
# rig_pick is the user at the portal's question; the browser's own questions
# are answered by hand. Run it through the sandbox wrapper.
#
#   rig_prospector.sh OUT.png
#
# While it runs, `rig-prospector/do` is a fifo: each line written to it is run
# inside the session (hearthctl, grim), its output in rig-prospector/said. An
# empty line with "end" stops it; it stops by itself after ten minutes.
#
# Needs the builds rig_share.sh needs, a build of Prospector, and python3.
set -eu
out=$(realpath -m "$1")
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
browser=${PROSPECTOR:-$de/../apps/prospector/build/prospector}
rig=$de/target/rig-prospector
bin=$rig/share
mkdir -p "$bin/release" "$rig/portals" "$rig/web"
ln -sfn "$debug/hearth-daemon" "$bin/release/hearth-daemon"
ln -sfn "$debug/hearthctl" "$bin/release/hearthctl"
cp --remove-destination "$debug/hearth-comp" "$bin/release/hearth-comp"
cp "$de/session/portals/forge.portal" "$de/session/portals/forge-portals.conf" "$rig/portals/"
[ -p "$rig/do" ] || mkfifo "$rig/do"

cat >"$rig/web/index.html" <<'HTML'
<!doctype html><title>PAGE ready</title>
<body style="margin:0;background:#222">
<button id="go" style="width:100vw;height:100vh;font-size:48px">share</button>
<video id="v" muted autoplay style="display:none"></video>
<script>
const v = document.getElementById("v"), c = document.createElement("canvas");
let frames = 0;
document.getElementById("go").onclick = async () => {
  try {
    const stream = await navigator.mediaDevices.getDisplayMedia({video: true});
    v.srcObject = stream;
    await v.play();
    const count = () => { frames++; v.requestVideoFrameCallback(count); };
    v.requestVideoFrameCallback(count);
    const track = stream.getVideoTracks()[0];
    track.onended = () => document.title = "PAGE ended " + frames;
    setInterval(() => {
      if (track.readyState !== "live") { document.title = "PAGE ended " + frames; return; }
      c.width = v.videoWidth; c.height = v.videoHeight;
      const g = c.getContext("2d");
      g.drawImage(v, 0, 0);
      const p = g.getImageData(c.width >> 1, c.height >> 1, 1, 1).data;
      document.title = "PAGE " + [p[0], p[1], p[2]].map(x => x.toString(16).padStart(2, "0")).join("") +
        " n=" + frames + " " + v.videoWidth + "x" + v.videoHeight;
    }, 200);
  } catch (e) { document.title = "PAGE error " + e.name + " " + e.message; }
};
</script>
HTML

cat >"$rig/colour.py" <<'PY'
import sys, gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, GLib, Gtk

win = Gtk.Window(title="CAST", resizable=True)
win.set_default_size(400, 260)
win.add_css_class("cast")
css = Gtk.CssProvider()
css.load_from_string("window.cast{background:#00ff00;}")
Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, 800)
now = ""

def look():
    global now
    try:
        colour = open(sys.argv[1]).read().strip()
    except OSError:
        return True
    if len(colour) == 6 and colour != now:
        now = colour
        css.load_from_string("window.cast{background:#%s;}" % colour)
    return True

GLib.timeout_add(20, look)
win.present()
GLib.MainLoop().run()
PY

cat >"$rig/hook.sh" <<'HOOK'
set -u
# Never anybody's real profile.
case $HOME in /tmp/*) ;; *) echo "HOME is $HOME, not a throwaway"; exit 1 ;; esac
"$BROKER" "launcher=$TS" "gate=$COMP" "gate=$PORTAL" "prompter=$PICK" >"$RIG/broker.log" 2>&1 &
for d in pipewire wireplumber; do
    bwrap --die-with-parent --bind / / --dev /dev -- /usr/bin/$d >"$RIG/$d.log" 2>&1 &
    sleep 1
done
HEARTH_CAST_DEBUG=1 "$PORTAL" >"$RIG/portal.log" 2>&1 &
sleep 0.5
XDG_DESKTOP_PORTAL_DIR="$RIG/portals" /usr/lib/xdg-desktop-portal --verbose >"$RIG/frontend.log" 2>&1 &
sleep 1
echo 00ff00 >"$RIG/colour"
python3 -I "$RIG/colour.py" "$RIG/colour" >"$RIG/window.log" 2>&1 &
"$PICK" CAST "$RIG" >"$RIG/pick.log" 2>&1 &
python3 -I -u -m http.server --bind 127.0.0.1 --directory "$RIG/web" 0 >"$RIG/web.log" 2>&1 &
web=$!
for _ in $(seq 50); do
    port=$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$RIG/web.log" | head -1)
    [ -n "$port" ] && break
    sleep 0.1
done
sleep 1
XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=forge QT_QPA_PLATFORM=wayland "$BROWSER" "http://127.0.0.1:$port/" >"$RIG/browser.log" 2>&1 &
browser=$!
: >"$RIG/said"
echo up >>"$RIG/said"
end=$((SECONDS + 600))
exec 4<>"$RIG/do"
while ((SECONDS < end)); do
    read -r -t 5 line <&4 || continue
    [ "$line" = end ] && break
    { eval "$line"; echo "--ok"; } >>"$RIG/said" 2>&1
done
kill $browser $web 2>/dev/null
HOOK

export CARGO_TARGET_DIR="$bin" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --env "RUST_LOG=hearth_comp=info,warn" --env FORGE_TEST_INPUT=1 --env "HEARTH_PORTAL_BIN=$debug/hearth-portal" --env HEARTH_SHELL_BIN=/usr/bin/true --wait 4 \
    --hook "RIG='$rig' TS='$debug/touchstone' PORTAL='$debug/hearth-portal' BROWSER='$(realpath "$browser")' BROKER='$debug/examples/rig_broker' PICK='$debug/examples/rig_pick' COMP='$bin/release/hearth-comp' bash '$rig/hook.sh'"
