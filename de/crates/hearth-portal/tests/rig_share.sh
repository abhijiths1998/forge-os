#!/usr/bin/env bash
# Sharing a window for real, in the headless rig: hearth-comp, the broker,
# hearth-portal with its producers, the installed xdg-desktop-portal and a
# private PipeWire. The consumers (cast_watch) ask the portal as apps do, one
# as the host and two in Touchstone's boxes; the user is rig_pick. Run it
# through the sandbox wrapper.
#
#   rig_share.sh OUT.png
#
# Needs a debug build of hearth-comp, hearth-daemon, hearthctl, hearth-portal,
# touchstone, the cast_watch, rig_broker and rig_pick examples, a build of the
# shell, zenity, jq, xdg-desktop-portal and GTK 4 for Python.
set -eu
out=$(realpath -m "$1")
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
rig=$de/target/rig-share
bin=$rig/share
mkdir -p "$bin/release" "$rig/portals" "$rig/data/applications"
ln -sfn "$debug/hearth-daemon" "$bin/release/hearth-daemon"
ln -sfn "$debug/hearthctl" "$bin/release/hearthctl"
cp --remove-destination "$debug/hearth-comp" "$bin/release/hearth-comp"
cp "$de/session/portals/forge.portal" "$de/session/portals/forge-portals.conf" "$rig/portals/"

entry() { # id, command
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\n' "$1" "$2" >"$rig/data/applications/$1.desktop"
}
entry org.example.cast "/opt/cast_watch portal 2 1"
entry org.example.other "/usr/bin/sh /opt/probe.sh"

# A second boxed app: what it finds without the portal, then its own share.
cat >"$rig/probe.sh" <<'PROBE'
echo "sockets: $(ls $XDG_RUNTIME_DIR | tr '\n' ' ')"
echo "pw-cli: $(timeout 3 pw-cli ls Node 2>&1 | head -2 | tr '\n' ' ')"
echo "nodes without the portal: $(timeout 3 pw-dump 2>/dev/null | grep -c PipeWire:Interface:Node)"
exec /opt/cast_watch portal 2 1
PROBE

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
/usr/lib/xdg-permission-store >"$RIG/store.log" 2>&1 &
sleep 0.5
RIG_STORE=1 "$BROKER" "launcher=$TS" "gate=$COMP" "gate=$PORTAL" "prompter=$PICK" >"$RIG/broker.log" 2>&1 &
# Forge's WirePlumber rule, as installed (RIG_WITHOUT_RULE: to see why).
if [ -z "${RIG_WITHOUT_RULE:-}" ]; then
    mkdir -p "$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d" "$XDG_DATA_HOME/wireplumber/scripts/forge"
    cp "$DE/session/wireplumber/50-forge-screen-share.conf" "$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/"
    cp "$DE/session/wireplumber/keep-portal-access.lua" "$XDG_DATA_HOME/wireplumber/scripts/forge/"
    # RIG_BROKEN_RULE: a rule that won't load must not stop WirePlumber.
    [ -z "${RIG_BROKEN_RULE:-}" ] || echo "no lua (" >"$XDG_DATA_HOME/wireplumber/scripts/forge/keep-portal-access.lua"
fi
for d in pipewire wireplumber; do
    export WIREPLUMBER_DEBUG=s-client:3
    bwrap --die-with-parent --bind / / --dev /dev -- /usr/bin/$d >"$RIG/$d.log" 2>&1 &
    sleep 1
done
portal() { HEARTH_CAST_DEBUG=1 "$PORTAL" >"$RIG/portal.log" 2>&1 & backend=$!; }
portal
sleep 0.5
XDG_DESKTOP_PORTAL_DIR="$RIG/portals" /usr/lib/xdg-desktop-portal --verbose >"$RIG/frontend.log" 2>&1 &
sleep 1
echo 00ff00 >"$RIG/colour"
python3 -I "$RIG/colour.py" "$RIG/colour" >"$RIG/window.log" 2>&1 &
zenity --info --title=SECRET --width=500 --text=SECRET >/dev/null 2>&1 &
for _ in $(seq 100); do
    sleep 0.2
    id=$(hearthctl state | sed -n '/CAST/s/^[^0-9]*\([0-9]*\).*/\1/p' | head -1)
    [ -n "$id" ] && break
done
sleep 1
"$PICK" CAST "$RIG" >"$RIG/pick.log" 2>&1 &
sleep 1 # until it is there to be asked

last() { grep '^pic' "$1" | tail -n 1; }
count() { grep -c '^pic' "$1"; }
pictured() { # log: waits for a picture
    for _ in $(seq 150); do grep -q '^pic' "$1" 2>/dev/null && return 0; sleep 0.1; done
    echo "no picture in ${1##*/}: $(tail -n 5 "$1")"
}
box() { # entry, log
    bwrap --die-with-parent --dev-bind / / --tmpfs /opt --ro-bind "$WATCH" /opt/cast_watch --ro-bind "$RIG/probe.sh" /opt/probe.sh -- "$TS" run --contained "$1" >"$RIG/$2" 2>&1 &
}
"$WATCH" portal 2 1 >"$RIG/host.log" 2>&1 &
host=$!
pictured "$RIG/host.log"
box org.example.cast boxed.log
pictured "$RIG/boxed.log"
box org.example.other other.log
pictured "$RIG/other.log"
echo "host: $(last "$RIG/host.log")"
echo "boxed: $(last "$RIG/boxed.log")"
echo "other: $(last "$RIG/other.log")"
nodes=$(pw-dump | jq -r '.[] | select(.type == "PipeWire:Interface:Node") | .info.props["node.name"] | select(startswith("hearth-cast"))' | tr '\n' ' ')
echo "WirePlumber: $(pgrep -xc wireplumber) running"
echo "producers: $(pgrep -fc "^hearth-portal cast$"); their nodes, to an unboxed program: $nodes"
for who in boxed other; do
    echo "$who is handed node $(sed -n 's/^node //p' "$RIG/$who.log") and sees nodes: $(grep '^sees PipeWire:Interface:Node' "$RIG/$who.log" | awk '{print $3, $4}' | tr '\n' ' ')"
    echo "$who sees: $(grep '^sees' "$RIG/$who.log" | awk '{print $2}' | sed 's/PipeWire:Interface://' | sort | uniq -c | tr '\n' ' ')"
done
grep -E '^(sockets|pw-cli|nodes without)' "$RIG/other.log"
pw-dump | jq -c '.[] | select(.type == "PipeWire:Interface:Client") | [.id, .info.props["pipewire.access"], .info.props["pipewire.access.effective"], .info.props["pipewire.access.portal.app_id"], .info.props["application.process.binary"], .permissions]' >"$RIG/clients.json"
echo 0000ff >"$RIG/colour"
sleep 1
echo "a change, 1 s later: host $(last "$RIG/host.log" | awk '{print $3}'), boxed $(last "$RIG/boxed.log" | awk '{print $3}'), other $(last "$RIG/other.log" | awk '{print $3}')"
# One consumer gone or stopped is nobody else's matter: each has its own stream.
kill -STOP $host
echo ff0000 >"$RIG/colour"
sleep 1
echo "host stopped: boxed $(last "$RIG/boxed.log" | awk '{print $3}'), other $(last "$RIG/other.log" | awk '{print $3}')"
kill -CONT $host
sleep 1
echo "host again: $(last "$RIG/host.log" | awk '{print $3}')"
kill $host
sleep 2
echo "host gone: producers left $(pgrep -fc "^hearth-portal cast$")"
# The portal dies: its producers end, and the pictures with them.
kill -9 $backend
sleep 1
a=$(count "$RIG/boxed.log")
echo ffff00 >"$RIG/colour"
sleep 1
echo "portal killed: producers left $(pgrep -fc "^hearth-portal cast$"), boxed got $(($(count "$RIG/boxed.log") - a)) more pictures"
pkill -f "^/opt/cast_watch" || true
portal
sleep 1
# The window closing ends the share.
"$WATCH" portal 2 1 >"$RIG/last.log" 2>&1 &
watcher=$!
pictured "$RIG/last.log"
echo "after the restart: $(last "$RIG/last.log") (a new question: $(grep -c '^asked' "$RIG/pick.log") asked in all)"
sleep 2
n=$(count "$RIG/last.log")
sleep 3
echo "nothing changing for 3 s: $(($(count "$RIG/last.log") - n)) more pictures"
hearthctl lock >/dev/null
sleep 1
n=$(count "$RIG/last.log")
echo 00ffff >"$RIG/colour"
"$WATCH" portal 2 1 >"$RIG/locked.log" 2>&1 &
asking=$!
sleep 3
echo "locked: $(($(count "$RIG/last.log") - n)) more pictures; a new share: $(tail -n 1 "$RIG/locked.log" | cut -c1-90), pictures $(count "$RIG/locked.log")"
kill $asking 2>/dev/null
hearthctl close "$id" >/dev/null
sleep 1
echo "window closed: producers left $(pgrep -fc "^hearth-portal cast$")"
kill $watcher 2>/dev/null
echo "--- activity"
head -c 900 "$XDG_STATE_HOME/touchstone/activity.json"; echo
HOOK

export CARGO_TARGET_DIR="$bin" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --data "$rig/data" --env "RUST_LOG=hearth_comp=info,warn" --env FORGE_TEST_INPUT=1 --env "HEARTH_PORTAL_BIN=$debug/hearth-portal" --env HEARTH_SHELL_BIN=/usr/bin/true --wait 4 \
    --hook "RIG_WITHOUT_RULE='${RIG_WITHOUT_RULE:-}' RIG_BROKEN_RULE='${RIG_BROKEN_RULE:-}' DE='$de' RIG='$rig' TS='$debug/touchstone' PORTAL='$debug/hearth-portal' WATCH='$debug/examples/cast_watch' BROKER='$debug/examples/rig_broker' PICK='$debug/examples/rig_pick' COMP='$bin/release/hearth-comp' bash '$rig/hook.sh'"
