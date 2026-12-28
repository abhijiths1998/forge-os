#!/usr/bin/env bash
# The whole chain on screen, without showing anything on yours: tools/shot.sh
# runs hearth-comp, the daemon and the shell in a headless weston; the hook
# adds the broker and a private PipeWire with a null speaker, then runs one of
# our Flutter apps and a probe in boxes. Run it through the sandbox wrapper.
#
#   rig.sh APP-BUNDLE-DIR PROGRAM OUT.png
#
# Needs a debug build of hearth-comp, hearth-daemon, hearthctl, touchstone and
# the rig_broker example.
set -eu
bundle=$(realpath "$1") program=$2 out=$(realpath -m "$3")
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
rig=$de/target/rig
mkdir -p "$rig/data/applications" "$rig/target"
ln -sfn "$debug" "$rig/target/release"

entry() { # id, command
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\n' "$1" "$2" >"$rig/data/applications/$1.desktop"
}
entry "org.forgeos.$program" "/opt/app/$program"
entry org.forgeos.rigprobe "/usr/bin/sh /opt/probe.sh"

# Half a minute of a loud square wave.
perl -e 'for my $i (0 .. 48000*30) { my $v = int($i / 100) % 2 ? -12000 : 12000; print pack("s<s<", $v, $v) }' >"$rig/tone.raw"

cat >"$rig/probe.sh" <<'PROBE'
# Inside a box. Plays a tone, then tries what it must not manage.
raw="--raw --rate=48000 --channels=2 --format=s16le"
echo "pulse=$PULSE_SERVER"
paplay $raw /opt/tone.raw &
player=$!
sleep 1
echo "playing=$(kill -0 $player 2>/dev/null && echo yes || echo no)"
echo "screenshot=$(grim /tmp/s.png 2>&1 | head -1)"
echo "clipboard=$(timeout 3 wl-paste 2>&1 | head -1)"
echo "record=$(timeout 2 parecord $raw /tmp/r.raw 2>&1 | head -1) bytes=$(stat -c%s /tmp/r.raw 2>/dev/null || echo 0)"
echo "others=$(pactl list short sink-inputs 2>&1 | head -1)"
echo "secrets=$(ls $XDG_RUNTIME_DIR | tr '\n' ' ')"
sleep 4
PROBE

cat >"$rig/hook.sh" <<'HOOK'
set -u
export TMPDIR=$RIG
"$BROKER" "launcher=$TS" "gate=$COMP" >"$RIG/broker.log" 2>&1 &
mkdir -p "$XDG_CONFIG_HOME/pipewire/pipewire.conf.d" "$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d"
cat >"$XDG_CONFIG_HOME/pipewire/pipewire.conf.d/null.conf" <<C
context.objects = [
{ factory = adapter args = { factory.name = support.null-audio-sink node.name = speaker media.class = Audio/Sink audio.position = [ FL FR ] object.linger = true } }
{ factory = adapter args = { factory.name = support.null-audio-sink node.name = mic media.class = Audio/Source/Virtual audio.position = [ FL FR ] object.linger = true } }
]
C
cat >"$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/none.conf" <<C
wireplumber.profiles = { main = { monitor.alsa = disabled monitor.bluez = disabled monitor.bluez.midi = disabled monitor.v4l2 = disabled monitor.libcamera = disabled support.reserve-device = disabled support.logind = disabled support.portal-permissionstore = disabled } }
C
for d in pipewire wireplumber pipewire-pulse; do
    bwrap --die-with-parent --bind / / --dev /dev -- /usr/bin/$d >"$RIG/$d.log" 2>&1 &
    sleep 1
done
pactl set-default-sink speaker
wl-copy "a secret on the host's clipboard"
box() { bwrap --die-with-parent --dev-bind / / --tmpfs /opt --ro-bind "$BUNDLE" /opt/app --ro-bind "$RIG/probe.sh" /opt/probe.sh --ro-bind "$RIG/tone.raw" /opt/tone.raw -- "$TS" run --contained "$1"; }
box "org.forgeos.$PROGRAM" >"$RIG/app.log" 2>&1 &
sleep 6
box org.forgeos.rigprobe >"$RIG/probe.log" 2>&1 &
sleep 3
# Is the box's tone at the speaker? (This is the host listening.)
timeout 2 parecord --latency-msec=20 --raw --rate=48000 --channels=2 --format=s16le --device=speaker.monitor "$RIG/heard.raw"
echo "speaker=$(perl -0777 -ne 'my $m = 0; for (unpack "s<*", $_) { $m = abs if abs > $m } print $m' "$RIG/heard.raw")"
echo "windows: $(hearthctl state 2>&1 | grep -E 'app_id|title|org\.' | head -20)"
echo "host.clipboard=$(wl-paste 2>&1)"
sleep 3
echo "--- probe"; cat "$RIG/probe.log"
echo "--- app"; tail -n 15 "$RIG/app.log"
echo "--- broker"; cat "$RIG/broker.log"
HOOK

# Short: unix socket paths have little room.
export CARGO_TARGET_DIR="$rig/target" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --data "$rig/data" --wait 4 \
    --hook "RIG='$rig' BUNDLE='$bundle' PROGRAM='$program' TS='$debug/touchstone' COMP='$debug/hearth-comp' BROKER='$debug/examples/rig_broker' bash '$rig/hook.sh'"
