#!/usr/bin/env bash
# Two real kdeconnectd, each with its own HOME and session bus, in two network
# namespaces joined by a veth pair: nothing can reach a real network. Needs the
# daemon's files unpacked (see README, "Testing against the real daemon").
#
#   test/rig/pair.sh PKG DEPS WORK CMD…
#
# CMD runs with A_BUS, B_BUS (D-Bus addresses), A_HOME, B_HOME set, and B_NS
# (pid to nsenter for B's network). Everything ends when CMD does.
set -eu
[[ ${WELD_RIG_INSIDE:-} ]] || exec env WELD_RIG_INSIDE=1 unshare --user --map-root-user --net --pid --fork --kill-child --mount-proc "$0" "$@"

pkg=$(realpath "$1") deps=$(realpath "$2") work=$(realpath -m "$3")
shift 3
mkdir -p "$work"

ip link set lo up
unshare --net sleep 600 &
B_NS=$!
sleep 0.3
ip link add wa type veth peer name wb
ip link set wb netns "$B_NS"
ip addr add 10.77.0.1/24 broadcast + dev wa
ip link set wa up
ip route add default dev wa
nsenter -t "$B_NS" -n sh -c 'ip link set lo up; ip addr add 10.77.0.2/24 broadcast + dev wb; ip link set wb up; ip route add default dev wb'

# A real link is not loopback: at memory speed an upload ends between two looks
# and can only be reported as handed over. Held to about Wi-Fi speed.
tc qdisc add dev wa root tbf rate "${WELD_RIG_RATE:-300mbit}" burst 256kb latency 50ms

start() { # name, netns command…
    local n=$1 h=$work/$1
    shift
    rm -rf "$h"
    mkdir -p "$h/.config" "$h/.cache" "$h/.local/share" "$h/Downloads"
    mkdir -m 700 "$h/run"
    local e=(env -i PATH=/usr/bin LANG=C.UTF-8 "HOME=$h" "XDG_RUNTIME_DIR=$h/run" "XDG_CONFIG_HOME=$h/.config"
        "XDG_CACHE_HOME=$h/.cache" "XDG_DATA_HOME=$h/.local/share" "XDG_DATA_DIRS=$pkg/usr/share:/usr/share"
        "DBUS_SESSION_BUS_ADDRESS=unix:path=$h/run/bus" "DBUS_SYSTEM_BUS_ADDRESS=unix:path=$h/no-system-bus"
        "LD_LIBRARY_PATH=$pkg/usr/lib:$deps/usr/lib" "QT_PLUGIN_PATH=$pkg/usr/lib/qt6/plugins"
        QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 QT_LOGGING_RULES='kdeconnect*=true')
    cat >"$h/bus.conf" <<X
<busconfig><type>session</type><listen>unix:path=$h/run/bus</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
X
    "${e[@]}" dbus-daemon --nofork --config-file="$h/bus.conf" >"$h/bus.log" 2>&1 &
    for _ in $(seq 50); do [[ -S $h/run/bus ]] && break; sleep 0.1; done
    # KDE Connect names itself after the host; give each a name of its own.
    printf '[General]\nname=Rig-%s\n' "$n" >"$h/.config/kdeconnect.conf.seed"
    mkdir -p "$h/.config/kdeconnect"
    printf '[General]\nname=Rig-%s\n' "$n" >"$h/.config/kdeconnect/config"
    "$@" "${e[@]}" "$pkg/usr/bin/kdeconnectd" >"$h/daemon.log" 2>&1 &
}
start A
start B nsenter -t "$B_NS" -n
export A_HOME=$work/A B_HOME=$work/B B_NS
export A_BUS=unix:path=$work/A/run/bus B_BUS=unix:path=$work/B/run/bus
sleep 2
"$@"
