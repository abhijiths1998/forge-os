#!/usr/bin/env bash
# The firewall against real packets: this computer, a neighbour on the network
# and a virtual machine, each a network namespace made for the run. Nothing of
# the computer's own network or firewall is touched.
#
#   test/run.sh
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
[[ ${1:-} == inside ]] || exec unshare -rn bash "$here/run.sh" inside
# Never anywhere with a network card.
[[ $(ip -o link | grep -vcE ': (lo|sit0|ip6tnl0)[:@]') == 0 ]] || { echo "not a namespace of its own" >&2; exit 1; }

T=$(mktemp -d)
pids=()
trap 'kill "${pids[@]}" 2>/dev/null; rm -rf "$T"' EXIT
export FORGE_FIREWALL_ROOT=$T/root
R=$FORGE_FIREWALL_ROOT
mkdir -p "$R/bin" "$R/etc" "$R/enabled" "$R/home"
cat >"$R/bin/systemctl" <<SH
#!/bin/bash
case \$1 in
is-enabled) [[ -e $R/enabled/\${!#} ]] ;;
is-active) [[ -e $R/active ]] ;;
*) echo "\$*" >>$R/systemctl.log ;;
esac
SH
chmod +x "$R/bin/systemctl"
fw() { "$here/../forge-firewall" "$@"; }

checks=0 failed=0
is() { # what wanted got
    checks=$((checks + 1))
    [[ $2 == "$3" ]] || { failed=$((failed + 1)); echo "FAIL: $1: wanted $2, got $3"; }
}

# Two neighbours: one on the local network, one a virtual machine on virbr0.
ip link set lo up
neighbour() { # variable host-interface subnet
    unshare -n sleep 300 &
    local pid=$!
    pids+=("$pid")
    for _ in $(seq 100); do [[ $(readlink /proc/$pid/ns/net) != "$(readlink /proc/$$/ns/net)" ]] && break; sleep 0.02; done
    ip link add "$2" type veth peer name "p$2"
    ip link set "p$2" netns "$pid"
    ip addr add "192.168.$3.1/24" dev "$2"
    ip -6 addr add "fd00:$3::1/64" dev "$2" nodad
    ip link set "$2" up
    nsenter -t "$pid" -n sh -c "ip link set lo up; ip addr add 192.168.$3.2/24 dev p$2; ip -6 addr add fd00:$3::2/64 dev p$2 nodad; ip link set p$2 up"
    printf -v "$1" %s "$pid"
}
neighbour lan eth0 77
neighbour vm virbr0 78

cat >"$T/serve.py" <<'PY'
import selectors, socket, sys
sel = selectors.DefaultSelector()
for port in map(int, sys.argv[1:]):
    for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
        for family, any_ in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")):
            s = socket.socket(family, kind)
            if family == socket.AF_INET6:
                s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            s.bind((any_, port))
            if kind == socket.SOCK_STREAM:
                s.listen()
            sel.register(s, selectors.EVENT_READ, kind)
print("ready", flush=True)
while True:
    for key, _ in sel.select():
        if key.data == socket.SOCK_STREAM:
            key.fileobj.accept()[0].close()
        else:
            _, who = key.fileobj.recvfrom(100)
            key.fileobj.sendto(b"yes", who)
PY
cat >"$T/probe.py" <<'PY'
import socket, sys
kind, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
family = socket.AF_INET6 if ":" in host else socket.AF_INET
s = socket.socket(family, socket.SOCK_STREAM if kind == "tcp" else socket.SOCK_DGRAM)
s.settimeout(0.3)
try:
    s.connect((host, port))
    if kind == "udp":
        s.send(b"?")
        s.recv(100)
    print("open")
except OSError:
    print("closed")
PY
PORTS="22 53 80 1714 1764 1765 5353 27036 9999"
serve() { # namespace-prefix...
    "$@" python3 -I "$T/serve.py" $PORTS >"$T/serving" &
    pids+=($!)
    for _ in $(seq 100); do grep -q ready "$T/serving" 2>/dev/null && return; sleep 0.05; done
    echo "no server" >&2
    exit 1
}
serve
: >"$T/serving"
serve nsenter -t "$lan" -n
in_lan() { nsenter -t "$lan" -n python3 -I "$T/probe.py" "$@"; }
in_vm() { nsenter -t "$vm" -n python3 -I "$T/probe.py" "$@"; }
ping_it() { nsenter -t "$lan" -n ping -c1 -W1 "$1" >/dev/null 2>&1 && echo open || echo closed; }
incoming() { # wanted port [udp-or-tcp...]
    local host kind
    for host in 192.168.77.1 fd00:77::1; do
        for kind in ${3:-tcp udp}; do is "incoming $kind $2 to $host" "$1" "$(in_lan "$kind" "$host" "$2")"; done
    done
}

# Without it, everything is reachable: the probes work.
incoming open 9999

# Somebody else's tables, as Docker and libvirt keep them.
nft -f - <<'NFT'
table ip docker_like {
    chain POSTROUTING {
        type nat hook postrouting priority srcnat; policy accept;
        ip saddr 172.17.0.0/16 masquerade
    }
    chain FORWARD {
        type filter hook forward priority filter; policy drop;
        iifname "docker0" accept
    }
}
NFT
theirs=$(nft list table ip docker_like)

# The first start on a computer with no firewall.
fw start
is "switched on" "enabled=yes first=on" "$(grep -E '^(enabled|first)=' "$R/etc/forge-firewall.conf" | paste -sd' ')"
is "the table is loaded" 0 "$(nft list table inet forge_firewall >/dev/null 2>&1; echo $?)"
for port in 22 80 1714 1764 9999 53; do incoming closed "$port"; done
incoming open 5353 udp
incoming closed 5353 tcp
for host in 192.168.77.1 fd00:77::1; do is "ping $host" open "$(ping_it "$host")"; done
# Outgoing, and the answers to it.
for host in 192.168.77.2 fd00:77::2; do
    for kind in tcp udp; do is "outgoing $kind to $host" open "$(python3 -I "$T/probe.py" $kind $host 80)"; done
done
is "this computer to itself" "open open" "$(python3 -I "$T/probe.py" tcp 127.0.0.1 80) $(python3 -I "$T/probe.py" udp ::1 80)"
is "a virtual machine asking for names" "open open" "$(in_vm udp 192.168.78.1 53) $(in_vm tcp fd00:78::1 80)"

# Phones: only when switched on, and only their ports.
fw allow phones
incoming open 1714
incoming open 1764
incoming closed 1765
incoming closed 22
fw deny phones
incoming closed 1714
fw allow steam
incoming open 27036 tcp
incoming closed 9999
fw allow ssh
incoming open 22 tcp
fw deny ssh
incoming closed 22 tcp
is "what the page reads" '{"enabled":true,"running":false,"phones":false,"steam":true,"ssh":false,"other":"","first":"on"}' "$(fw status --json)"

# Off and on again; nobody else's rules are touched.
fw off
incoming open 9999
is "no table when off" 1 "$(nft list table inet forge_firewall >/dev/null 2>&1; echo $?)"
is "stays off at the next start" 1 "$(fw start; nft list table inet forge_firewall >/dev/null 2>&1; echo $?)"
fw on
incoming closed 9999
fw stop
incoming open 9999
is "another's table, untouched" "$theirs" "$(nft list table ip docker_like)"

# A word that is not one of the three changes nothing.
is "unknown thing" 1 "$(fw allow everything >/dev/null 2>&1; echo $?)"
printf 'enabled=yes\nphones=$(touch %s/ran)\nssh=yes; true\n' "$T" >"$R/etc/forge-firewall.conf"
fw start
is "the file is read, not run" "no" "$([[ -e $T/ran ]] && echo yes || echo no)"
incoming closed 22 tcp
incoming closed 1714 tcp

# Loading that fails leaves what was there, and never touches outgoing.
printf 'enabled=yes\nphones=no\n' >"$R/etc/forge-firewall.conf"
printf '#!/bin/bash\n[[ $1 == -f ]] && exit 1\nexec /usr/bin/nft "$@"\n' >"$R/bin/nft"
chmod +x "$R/bin/nft"
is "a failed load says so" 1 "$(fw allow phones >/dev/null 2>&1; echo $?)"
is "and is not remembered" no "$(sed -n 's/^phones=//p' "$R/etc/forge-firewall.conf")"
incoming closed 1714 tcp
is "outgoing after it" open "$(python3 -I "$T/probe.py" tcp 192.168.77.2 80)"
rm "$R/bin/nft"
fw stop

# The first start where something else is already a firewall.
first() { # wanted-first wanted-enabled
    rm -f "$R/etc/forge-firewall.conf"
    fw start
    is "first start" "enabled=$2 first=$1" "$(grep -E '^(enabled|first)=' "$R/etc/forge-firewall.conf" | paste -sd' ')"
    fw stop
}
for unit in firewalld nftables iptables; do
    touch "$R/enabled/$unit.service"
    first "other:$unit" no
    rm "$R/enabled/$unit.service"
done
mkdir -p "$R/etc/ufw"
echo ENABLED=yes >"$R/etc/ufw/ufw.conf"
first other:ufw no
echo ENABLED=no >"$R/etc/ufw/ufw.conf"
first on yes
nft 'add table ip own; add chain ip own INPUT { type filter hook input priority filter; policy drop; }'
first other:rules no
nft delete table ip own
# What was in use keeps working.
touch "$R/enabled/sshd.service"
mkdir -p "$R/home/me/.config/kdeconnect"
printf '[abc123]\nname=Pixel\n' >"$R/home/me/.config/kdeconnect/trusted_devices"
first on yes
is "ssh and phones kept" "phones=yes ssh=yes" "$(grep -E '^(phones|ssh)=' "$R/etc/forge-firewall.conf" | paste -sd' ')"

# sshd on other ports than 22.
ssh_rule() { fw rules | grep -A1 "Remote login" | tail -1 | xargs; }
is "ssh port, none named" "tcp dport { 22 } accept" "$(ssh_rule)"
mkdir -p "$R/etc/ssh/sshd_config.d"
printf "#Port 22\nPort 2222 # mine\nport=2222\nListenAddress [::]:2200\nListenAddress ::1\nPort 1; drop\nPort 99999\n" >"$R/etc/ssh/sshd_config"
echo "Port 2022" >"$R/etc/ssh/sshd_config.d/10-own.conf"
is "ssh ports as sshd has them" "tcp dport { 2222,2200,2022 } accept" "$(ssh_rule)"
fw start
is "they load" 0 "$?"
rm -r "$R/etc/ssh"

echo "$checks checks, $failed failed"
((!failed))
