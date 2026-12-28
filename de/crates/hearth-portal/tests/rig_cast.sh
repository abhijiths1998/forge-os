#!/usr/bin/env bash
# `hearth-portal cast` under load, in the headless rig: hearth-comp and a
# private PipeWire. After every change the consumer's last picture must be the
# window's current one (its size and its colour) within a second.
#
#   rig_cast.sh OUT.png [part…]     parts: resize starts slow two gst lock
#                                   lost screen pointer (SCALE=1.5 for another scale)
#
# Needs a debug build of hearth-comp, hearth-daemon, hearthctl, hearth-portal
# and the cast_watch example, a build of the shell, gst-launch-1.0 and GTK 4
# for Python. The lock part types a password, so it runs only against the
# fake-auth compositor (FAKE_COMP=…, see rig_share.sh).
set -eu
out=$(realpath -m "$1")
shift
parts=${*:-resize starts slow two gst lock}
de=$(cd "$(dirname "$0")/../../.." && pwd)
debug=${CARGO_TARGET_DIR:-$de/target}/debug
rig=$de/target/rig-cast
bin=$rig/share
mkdir -p "$bin/release"
ln -sfn "$debug/hearth-daemon" "$bin/release/hearth-daemon"
ln -sfn "$debug/hearthctl" "$bin/release/hearthctl"
# A copy of the compositor of its own (see rig_share.sh).
cp --remove-destination "${FAKE_COMP:-$debug/hearth-comp}" "$bin/release/hearth-comp"
lock=yes
if grep -q pam_start "$bin/release/hearth-comp"; then lock=; fi

cat >"$rig/colour.py" <<'PY'
import sys, gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, GLib, Gtk

win = Gtk.Window(title="CAST", resizable=True)
win.set_default_size(400, 260)
win.add_css_class("cast")
css = Gtk.CssProvider()
css.load_from_string("window.cast{background:#000000;}")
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
for d in pipewire wireplumber; do
    bwrap --die-with-parent --bind / / --dev /dev -- /usr/bin/$d >"$RIG/$d.log" 2>&1 &
    sleep 1
done
echo 000000 >"$RIG/colour"
python3 -I "$RIG/colour.py" "$RIG/colour" >"$RIG/window.log" 2>&1 &
for _ in $(seq 100); do
    sleep 0.2
    id=$(hearthctl state | sed -n '/CAST/s/^[^0-9]*\([0-9]*\).*/\1/p' | head -1)
    [ -n "$id" ] && break
done
sleep 1
n=0
next() { n=$((n + 1)); want=$(printf '%02x%02x%02x' $((40 + n % 200)) $((255 - n * 7 % 200)) $((30 + n * 13 % 200))); echo "$want" >"$RIG/colour"; }
now() { date +%s%3N; }
last() { tail -n 1 "$1" 2>/dev/null; }
# Waits for a picture of this size (any if empty) and the wanted colour. Sets
# `took` in milliseconds, or fails after `limit`.
limit=1000
caught() { # log size
    local from=$(now) line
    while :; do
        line=$(last "$1")
        took=$(($(now) - from))
        case $line in "pic "${2:-*}" $want "*) return 0 ;; esac
        ((took > limit)) && return 1
        sleep 0.02
    done
}
produce() { # tag
    HEARTH_CAST_DEBUG=1 "$PORTAL" cast >"$RIG/producer-$1.log" 2>&1 < <(echo "${source:-titled:CAST} ${pointer:-0}"; exec sleep 900) &
    producer=$!
    node=hearth-cast-$producer
    for _ in $(seq 100); do grep -q '^node ' "$RIG/producer-$1.log" && return 0; sleep 0.02; done
    echo "producer $1 did not start: $(tail -3 "$RIG/producer-$1.log")"
    return 1
}
watch() { # log [ms]
    "$WATCH" "$node" "${2:-0}" >"$1" 2>"$1.err" &
    watcher=$!
}
ticks() { awk '{print $14 + $15}' "/proc/$1/stat"; }
frames() { grep -c '^cast frame' "$1"; }
sizes() { # log: learns the two sizes a resize alternates between
    next; sleep 1.5; a=$(last "$1" | awk '{print $2}')
    hearthctl maximize "$id" >/dev/null; next; sleep 1.5; b=$(last "$1" | awk '{print $2}')
    size=$b
    echo "  sizes: $a $b"
}
flip() { hearthctl maximize "$id" >/dev/null; [ "$size" = "$a" ] && size=$b || size=$a; }
resizes() { # times, logs…
    local times=$1 i log bad=0 worst=0
    shift
    for i in $(seq "$times"); do
        flip; next
        for log in "$@"; do
            if caught "$log" "$size"; then ((took > worst)) && worst=$took; else
                bad=$((bad + 1)); echo "  stale #$i in ${log##*/}: want $size $want, have $(last "$log")"
            fi
        done
        ((bad > 5)) && break
    done
    echo "  $i resizes, $bad stale, slowest ${worst} ms"
}
still() { # log producer-tag
    sleep 1
    local f=$(frames "$RIG/producer-$2.log") p=$(wc -l <"$1") t=$(ticks $producer)
    sleep 4
    echo "  still window, 4 s: $(($(frames "$RIG/producer-$2.log") - f)) frames made, $(($(wc -l <"$1") - p)) pictures, source used $((($(ticks $producer) - t) * 10)) ms of CPU"
}
# What a source and a consumer made this moment see: the window as it is.
truth() {
    local mine=$producer its=$watcher theirs=$node
    real=
    produce truth && watch "$RIG/truth.pics" && sleep 0.6 && { until [ -s "$RIG/truth.pics" ]; do sleep 0.1; done; } && real=$(last "$RIG/truth.pics" | awk '{print $2}')
    kill $watcher $producer 2>/dev/null
    wait $watcher $producer 2>/dev/null
    producer=$mine watcher=$its node=$theirs
}
# After a burst of resizes the window may have ended at either size: the colour
# has to arrive in time, and the size has to be the one a new share sees.
burst() { # log
    local have
    caught "$1" "" || {
        echo "  no new picture: want $want, have $(last "$1")"
        limit=15000; caught "$1" "" && echo "    came $((took + 1000)) ms after" || {
            echo "    never came"
            { pw-link -l; pw-top -b -n 2; pw-dump | jq -c '.[] | select(.info.props["node.name"] != null) | [.info.props["node.name"], .info.state, .info.error]'; } >"$RIG/never.txt" 2>&1
        }
        limit=1000
        return 1
    }
    ((took > worst)) && worst=$took
    sleep 0.5
    truth
    have=$(last "$1" | awk '{print $2}')
    size=$real
    [ "$have" = "$real" ] || { echo "  old size: the window is $real, have $have"; return 1; }
}
has() { case " $PARTS " in *" $1 "*) ;; *) return 1 ;; esac; }

if has resize; then
    echo "== 200 resizes"
    produce r; watch "$RIG/r.pics"
    sizes "$RIG/r.pics"
    still "$RIG/r.pics" r
    resizes 200 "$RIG/r.pics"
    # Faster than any picture can follow, then the last one counts.
    bad=0 worst=0
    for i in $(seq 30); do
        for _ in 1 2 3 4 5; do hearthctl maximize "$id" >/dev/null; next; sleep 0.0$((i % 9)); done
        burst "$RIG/r.pics" || bad=$((bad + 1))
        ((bad > 5)) && break
    done
    echo "  $i bursts of 5 resizes, $bad stale, slowest ${worst} ms"
    still "$RIG/r.pics" r
    echo "  producer alive: $(kill -0 $producer 2>/dev/null && echo yes || echo no), rss $(ps -o rss= $producer) kB, $(ls /proc/$producer/fd | wc -l) fds"
    kill $watcher $producer 2>/dev/null
fi
if has starts; then
    echo "== 200 starts and stops"
    bad=0 worst=0
    for i in $(seq 200); do
        next
        produce s || { bad=$((bad + 1)); continue; }
        watch "$RIG/s.pics"
        if caught "$RIG/s.pics" ""; then ((took > worst)) && worst=$took; else
            bad=$((bad + 1)); echo "  start $i: want $want, have $(last "$RIG/s.pics")"; tail -n 3 "$RIG/producer-s.log"
        fi
        # Sometimes the consumer leaves first, sometimes the source.
        if ((i % 2)); then kill $watcher; kill $producer; else kill $producer; kill $watcher; fi 2>/dev/null
        wait $producer $watcher 2>/dev/null
        ((bad > 5)) && break
    done
    echo "  $i starts, $bad failed, slowest first picture ${worst} ms"
fi
if has slow; then
    export CAST_WATCH_LOG=1
    for ms in ${SLOW:-100 300}; do
        echo "== a consumer that sits $ms ms on each picture"
        produce w$ms; watch "$RIG/w.pics" $ms
        sizes "$RIG/w.pics"
        resizes 50 "$RIG/w.pics"
        bad=0 worst=0
        for i in $(seq 20); do
            for _ in $(seq $((10 + i % 2))); do hearthctl maximize "$id" >/dev/null; next; done
            burst "$RIG/w.pics" || bad=$((bad + 1))
            ((bad > 3)) && break
        done
        echo "  $i bursts of 10 or 11, $bad stale, slowest ${worst} ms"
        kill $watcher $producer 2>/dev/null
    done
fi
if has two; then
    echo "== two consumers"
    produce t; watch "$RIG/t1.pics"; one=$watcher
    sizes "$RIG/t1.pics"
    bad=0 worst=0 stalled=0 hung=0
    for i in $(seq 40); do
        # A second one comes to a window that stays as it is.
        watch "$RIG/t2.pics"; two=$watcher
        if caught "$RIG/t2.pics" "$size"; then ((took > worst)) && worst=$took; else
            bad=$((bad + 1)); echo "  newcomer $i: want $size $want, have $(last "$RIG/t2.pics")"
        fi
        flip; next
        for log in "$RIG/t1.pics" "$RIG/t2.pics"; do
            caught "$log" "$size" || { bad=$((bad + 1)); echo "  both $i: ${log##*/} want $size $want, have $(last "$log")"; }
        done
        # And goes, politely or not, or stops reading for a while first.
        case $((i % 3)) in
            0) kill $two ;;
            1) kill -9 $two ;;
            2) kill -STOP $two; flip; next
               # PipeWire shares a node's buffers between its consumers, so
               # one that stops reading holds up the other: counted apart.
               hung=$((hung + 1)); caught "$RIG/t1.pics" "$size" || stalled=$((stalled + 1))
               kill -CONT $two
               caught "$RIG/t2.pics" "$size" || { bad=$((bad + 1)); echo "  woken $i: want $size $want, t2 $(last "$RIG/t2.pics")"; }
               kill -9 $two ;;
        esac
        wait $two 2>/dev/null
        flip; next
        caught "$RIG/t1.pics" "$size" || { bad=$((bad + 1)); echo "  after it left $i: want $size $want, have $(last "$RIG/t1.pics")"; }
        ((bad > 5)) && break
    done
    echo "  $i rounds, $bad stale, slowest newcomer ${worst} ms"
    echo "  one consumer stopped: the other stalled in $stalled of $hung"
    # The only consumer dies; the next finds the source working.
    kill -9 $one; wait $one 2>/dev/null
    flip; next; sleep 1
    watch "$RIG/t3.pics"
    caught "$RIG/t3.pics" "$size" && echo "  after all were gone: current in $took ms" || echo "  after all were gone: STALE $(last "$RIG/t3.pics")"
    still "$RIG/t3.pics" t
    kill $watcher $producer 2>/dev/null
fi
if has gst; then
    echo "== gstreamer's pipewiresrc, 200 resizes"
    gst-inspect-1.0 pipewiresrc >/dev/null 2>&1 # this HOME's plugin list
    produce g
    # Every picture, whole and unconverted, over the one before.
    : >"$RIG/g.raw"
    timeout 300 gst-launch-1.0 -q pipewiresrc target-object="$node" ! video/x-raw,format=BGRx ! multifilesink location="$RIG/g.raw" >"$RIG/g.err" 2>&1 &
    c=$!
    from=$(now)
    until [ -s "$RIG/g.raw" ]; do sleep 0.05; (($(now) - from > 20000)) && break; done
    echo "  first picture after $(($(now) - from)) ms"
    bad=0 worst=0
    for i in $(seq 200); do
        hearthctl maximize "$id" >/dev/null; next
        from=$(now)
        while :; do
            # The middle of the last picture, its width told by its length.
            case $(stat -c %s "$RIG/g.raw" 2>/dev/null) in
                416000) at=$(((130 * 400 + 200) * 4)) ;;
                7021952) at=$(((461 * 1904 + 952) * 4)) ;;
                *) at=0 ;;
            esac
            have=$(tail -c +$((at + 1)) "$RIG/g.raw" 2>/dev/null | head -c 4 | od -An -tx1 | awk '{print $3 $2 $1}')
            took=$(($(now) - from))
            [ "$have" = "$want" ] && { ((took > worst)) && worst=$took; break; }
            ((took > limit)) && { bad=$((bad + 1)); echo "  stale $i: want $want, have $have"; break; }
            sleep 0.02
        done
        ((bad > 5)) && break
    done
    echo "  $i resizes, $bad stale, slowest $worst ms; $(head -c 200 "$RIG/g.err")"
    kill $c $producer 2>/dev/null
fi
if has lock; then
    if [ -z "$LOCK" ]; then echo "== lock: not tried (this compositor would ask PAM)"; else
    echo "== 20 locks and unlocks"
    produce l; watch "$RIG/l.pics"
    sizes "$RIG/l.pics"
    # Types the password and waits for the compositor to say it is unlocked:
    # the second starts there.
    unlock() {
        for key in 33 24 19 34 18 28; do hearthctl test key $key >/dev/null; done
        for _ in $(seq 300); do hearthctl state | grep -q '\[locked\]' || return 0; sleep 0.02; done
        echo "  still locked"
    }
    leaked=0 bad=0 worst=0
    for i in $(seq 20); do
        hearthctl lock; sleep 1
        before=$(wc -l <"$RIG/l.pics")
        next; ((i % 2)) && flip
        sleep 1.5
        leaked=$((leaked + $(wc -l <"$RIG/l.pics") - before))
        unlock
        limit=1000
        if caught "$RIG/l.pics" "$size"; then ((took > worst)) && worst=$took; else
            bad=$((bad + 1)); echo "  unlock $i: want $size $want, have $(last "$RIG/l.pics")"
        fi
        sleep 1
        ((bad > 5)) && break
    done
    echo "  $i locks, $leaked pictures while locked, $bad stale, slowest after the unlock ${worst} ms"
    kill $watcher $producer 2>/dev/null
    fi
fi
# The picture as it is, BGRx: how many pixels of two differ.
differ() { perl -e 'local $/; my @p = map { open my $f, "<", $_ or die; <$f> } @ARGV; my $x = $p[0] ^ $p[1]; my $n = () = $x =~ /(?=[^\0])./gs; print length($p[0]) == length($p[1]) ? $n : -1' "$1" "$2"; }
# Where they differ: left, top, right, bottom, for a picture `w` wide.
where() { perl -e '$w = shift; local $/; @p = map { open my $f, "<", $_ or die; <$f> } @ARGV; $x = $p[0] ^ $p[1]; @x = @y = (); while ($x =~ /(?=[^\0])./gs) { $i = int((pos($x)) / 4); push @x, $i % $w; push @y, int($i / $w) } if (@x) { @x = sort { $a <=> $b } @x; @y = sort { $a <=> $b } @y; print "$x[0],$y[0] $x[-1],$y[-1]" }' "$@"; }
# The colour at a point of a picture `w` wide.
pixel() { tail -c +$((($3 * $4 + $2) * 4 + 1)) "$1" | head -c 4 | od -An -tx1 | awk '{print $3 $2 $1}'; }
if has screen; then
    echo "== the screen, scale $SCALE"
    source=screen:nested
    produce sc; CAST_WATCH_KEEP="$RIG/sc.raw" watch "$RIG/sc.pics"
    hearthctl maximize "$id" >/dev/null
    bad=0 worst=0
    for i in $(seq 40); do
        next
        caught "$RIG/sc.pics" "1920x1080" || { bad=$((bad + 1)); echo "  change $i: want $want, have $(last "$RIG/sc.pics")"; }
        ((took > worst)) && worst=$took
        ((bad > 5)) && break
    done
    echo "  $i changes, $bad stale, slowest ${worst} ms, $(stat -c %s "$RIG/sc.raw") bytes a picture"
    still "$RIG/sc.pics" sc
    from=$(now)
    hearthctl test size 0 0 >/dev/null
    while kill -0 $producer 2>/dev/null && (($(now) - from < 3000)); do sleep 0.02; done
    echo "  screen unplugged: source $(kill -0 $producer 2>/dev/null && echo still running || echo "gone after $(($(now) - from)) ms")"
    n1=$(wc -l <"$RIG/sc.pics"); next; sleep 1; echo "  pictures after that: $(($(wc -l <"$RIG/sc.pics") - n1))"
    kill $watcher $producer 2>/dev/null
    hearthctl test size 1920 1080 >/dev/null
    sleep 1
    hearthctl maximize "$id" >/dev/null
    unset source
fi
if has pointer; then
    echo "== the pointer, scale $SCALE"
    at() { hearthctl test pointer "$1" "$2" >/dev/null; sleep 0.6; }
    hearthctl maximize "$id" >/dev/null
    next
    # Logical points: inside the maximised window, and on the panel above it.
    inside() { at 400 300; }
    away() { at 3 3; }
    for src in titled:CAST screen:nested; do
        for p in 1 0; do
            source=$src pointer=$p
            produce p; CAST_WATCH_KEEP="$RIG/p.raw" watch "$RIG/p.pics"
            away; cp "$RIG/p.raw" "$RIG/p.away"
            inside; cp "$RIG/p.raw" "$RIG/p.in"
            away
            [ "$src$p" = screen:nested0 ] && echo "  differs at: $(where 1920 "$RIG/p.away" "$RIG/p.in")"
            echo "  $src, asked $p: over the window $(differ "$RIG/p.away" "$RIG/p.in") bytes differ; gone again: $(differ "$RIG/p.away" "$RIG/p.raw")"
            kill $watcher $producer 2>/dev/null
            wait $watcher $producer 2>/dev/null
        done
    done
    # Over another window that covers it, and on another workspace.
    source=titled:CAST pointer=1
    produce p; CAST_WATCH_KEEP="$RIG/p.raw" watch "$RIG/p.pics"
    away; cp "$RIG/p.raw" "$RIG/p.away"
    zenity --info --title=COVER --width=900 --height=700 --text=COVER >/dev/null 2>&1 &
    cover=$!
    sleep 2
    over=$(hearthctl state | sed -n '/COVER/s/^[^0-9]*\([0-9]*\).*/\1/p' | head -1)
    hearthctl maximize "$over" >/dev/null
    next; sleep 0.5; away; cp "$RIG/p.raw" "$RIG/p.away"
    at 400 300
    echo "  another window in front, pointer on it: $(differ "$RIG/p.away" "$RIG/p.raw") bytes differ"
    kill $cover; sleep 1
    hearthctl workspace 2 >/dev/null; sleep 1
    at 500 400
    echo "  on another workspace: $(differ "$RIG/p.away" "$RIG/p.raw") bytes differ"
    hearthctl workspace 1 >/dev/null
    kill $watcher $producer 2>/dev/null
    hearthctl maximize "$id" >/dev/null
    unset source pointer
fi
if has lost; then
    echo "== the buffers are lost after the 20th picture"
    HEARTH_CAST_LOSE=20 produce h; watch "$RIG/h.pics"
    sizes "$RIG/h.pics"
    bad=0 worst=0 healed=0 limit=4000
    for i in $(seq 40); do
        next
        caught "$RIG/h.pics" "$size" || { bad=$((bad + 1)); echo "  change $i: want $want, have $(last "$RIG/h.pics")"; }
        ((took > worst)) && worst=$took
        sleep 0.1
    done
    limit=1000
    echo "  40 changes, $bad stale, slowest ${worst} ms; rebuilt $(grep -c 'stuck' "$RIG/producer-h.log") times"
    kill $watcher $producer 2>/dev/null
fi
# The window closing ends the source.
produce e; watch "$RIG/e.pics"; sleep 1
hearthctl close "$id" >/dev/null; sleep 1
echo "window closed: producer $(kill -0 $producer 2>/dev/null && echo still running || echo gone)"
kill $watcher $producer 2>/dev/null
echo "compositor alive: $(hearthctl state >/dev/null && echo yes || echo no)"
HOOK

printf '[[outputs]]\nname = "nested"\nscale = %s\n' "${SCALE:-1}" >"$rig/forge.toml"
export CARGO_TARGET_DIR="$bin" TMPDIR=${RIG_TMP:-/tmp}
"$de/tools/shot.sh" --out "$out" --config "$rig/forge.toml" --env "RUST_LOG=hearth_comp=info,warn" --env FORGE_TEST_INPUT=1 --env "HEARTH_SHELL_BIN=$debug/hearth-portal" --wait 4 \
    --hook "SCALE='${SCALE:-1}' RIG='$rig' PARTS='$parts' PORTAL='$debug/hearth-portal' WATCH='$debug/examples/cast_watch' LOCK='$lock' bash '$rig/hook.sh'"
