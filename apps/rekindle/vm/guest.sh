#!/bin/bash
# Runs in the test machine at every start (vm/run.sh). The step it is on is kept
# in /var/log/vmtest, which going back does not turn back.
exec >/dev/ttyS0 2>&1
export HOME=/root
D=/var/log/vmtest
say() { echo "VMTEST $*"; }
fail() {
    say "FAIL $*"
    say "state: $(cat /var/lib/rekindle/state.json 2>/dev/null)"
    cat $D/apply.log $D/back.log 2>/dev/null
    tail -30 /var/log/rekindle.log 2>/dev/null
    journalctl -b -n 40 --no-pager -u rekindle-watch -u rekindle-update -u polkit
    sync
    systemctl poweroff
    exit 0
}
sub=$(findmnt -nvo FSROOT /)
kernel=$(uname -r)
say "up: root $sub kernel $kernel step $(cat $D/step 2>/dev/null)"
modprobe dummy && [ -d /usr/lib/modules/"$kernel" ] || fail "the running kernel has no modules"
# "early" runs before the watch service, which restarts the old system at once.
if [ "$sub" = /@rekindle-before ]; then
    if [ "${1:-}" = early ]; then
        say "OK started from the old entry: kernel $kernel, modules loaded, $(tr ' ' '\n' </proc/cmdline | grep BOOT_IMAGE)"
        echo "$kernel" >>$D/old-entry
        sync
    fi
    exit 0
fi
[ "${1:-}" != early ] || exit 0
sleep 8
step=$(cat $D/step 2>/dev/null || echo broken)
next() { echo "$1" >$D/step; sync; }
arch() { rm -rf /var/log/vmtest/arch; cp -a $D/arch-"$1" $D/arch; }
json() { rekindle --json "$@"; }
want_state() { json status | grep -q "\"state\":\"$1\"" || fail "state is not $1: $(json status)"; }
update() { # apply arguments
    json check >/dev/null || fail "check: $(json status)"
    json download >/dev/null || fail "download: $(json status)"
    json apply "$@" >$D/apply.log || fail "apply: $(cat $D/apply.log)"
}
old_system() {
    case $kernel in 6.18*) ;; *) fail "not the old kernel: $kernel" ;; esac
    pacman -Q hearth | grep -q "1.0-1" || fail "not the old packages: $(pacman -Q hearth linux)"
    cmp -s /boot/vmlinuz-linux /usr/lib/modules/"$kernel"/vmlinuz || fail "/boot holds another kernel"
}
new_system() {
    case $kernel in 7.*) ;; *) fail "not the new kernel: $kernel" ;; esac
    pacman -Q hearth | grep -q "1.0-2" || fail "not the new packages: $(pacman -Q hearth linux)"
}
fill_boot() { # room for the update, none for a second copy of the old kernel
    free=$(df --output=avail -B1M /boot | tail -1)
    dd if=/dev/zero of=/boot/filler bs=1M count=$((free - 100)) status=none
}

# SCENARIO=soname (vm/build.sh): Arch renames a library that Etch loads.
if [ "$(cat $D/scenario)" = soname ]; then
    why="Etch still needs libforgetest.so.0; the system part waits for a new Etch."
    case $step in
    broken)
        pacman -Q etch libforgetest | tr '\n' ' ' | grep -q "etch 1.0-1 libforgetest 1-1" || fail "not as built"
        arch good
        update --no-restart
        want_state needs-restart
        next after-soname
        say "installing while Arch would take a library away"
        systemctl reboot
        ;;
    after-soname)
        case $kernel in 6.18*) ;; *) fail "the system part was installed: $kernel" ;; esac
        pacman -Q etch hearth libforgetest | tr '\n' ' ' | grep -q "etch 1.0-1 hearth 1.0-2 libforgetest 1-1" ||
            fail "wrong packages: $(pacman -Q etch hearth libforgetest)"
        [ -e /usr/lib/libforgetest.so.0 ] || fail "the library is gone"
        say "OK Forge's part was installed alone, the system part waits"
        json check >/dev/null || fail "check: $(json status)"
        want_state waiting
        json status | grep -qF "$why" || fail "not said why: $(json status)"
        say "OK said why: $why"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=dkms (vm/build.sh): three kernels, and a driver that only ever
# compiled for the running one, as NVIDIA's on a laptop with LTS beside others.
if [ "$(cat $D/scenario)" = dkms ]; then
    has() { dkms status | grep -q "^$1/1.0, $2, .*: installed"; }
    drivers() { # release of the running kernel's line
        has standin "$1" && ! has standin "$1-two" && ! has standin "$1-three" &&
            has pad "$1" && has pad "$1-two" && has pad "$1-three" || fail "drivers: $(dkms status)"
    }
    case $step in
    broken)
        drivers "$kernel"
        arch good
        update --no-restart
        want_state needs-restart
        next after-dkms
        say "updating three kernels, two without the stand-in driver"
        systemctl reboot
        ;;
    after-dkms)
        new_system
        [ "$(pacman -Q linux linux-two linux-three | grep -c ' 7.0-2$')" = 3 ] || fail "not all kernels: $(pacman -Q linux linux-two linux-three)"
        failed=$(grep -c "Bad return status for module build" /var/log/rekindle.log)
        [ "$failed" = 2 ] || fail "$failed builds failed, not 2"
        drivers "$kernel"
        grep -Eq '"phase": *"(installed|good)"' /var/lib/rekindle/state.json || fail "not installed: $(cat /var/lib/rekindle/state.json)"
        say "OK three kernels updated; the driver two of them never had did not stop it"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

case $step in
broken)
 # A kernel update after which the system does not start.
    arch broken
    update --no-restart
    want_state needs-restart
    next after-broken
    say "installing a kernel that will not start"
    systemctl reboot
    ;;
after-broken)
    old_system
    grep -q . $D/old-entry || fail "the old entry was never booted"
    want_state went-back
    say "OK the computer went back by itself: $(json status | grep -o '"message":"[^"]*"')"
    arch good
    update --no-restart
    next after-good
    say "installing a good update"
    systemctl reboot
    ;;
after-good)
    new_system
    # Somebody logs in on the screen. No getty may take that screen: it would
    # hang up the terminal under the login.
    systemctl mask --runtime autovt@tty2.service getty@tty2.service
    systemd-run --unit=someone -p PAMName=login -p User=root -p TTYPath=/dev/tty2 -p StandardInput=tty \
        -E XDG_SESSION_TYPE=wayland -E XDG_SESSION_CLASS=user -E XDG_SEAT=seat0 -E XDG_VTNR=2 sleep 600
    timeout 20 chvt 2 || say "chvt did not return"
    for _ in $(seq 40); do
        say "waiting $(cut -d' ' -f1 /proc/uptime): someone is $(systemctl is-active someone), $(loginctl list-sessions --no-legend | wc -l) sessions"
        grep -q '"phase": *"good"' /var/lib/rekindle/state.json && break
        for s in $(loginctl list-sessions --no-legend | awk '{print $1}'); do
            say "waiting $(cut -d' ' -f1 /proc/uptime) session $s $(loginctl show-session "$s" -pClass -pType -pState -pTimestampMonotonic | tr '\n' ' ')"
        done
        sleep 5
    done
    grep -q '"phase": *"good"' /var/lib/rekindle/state.json || fail "not marked good: $(loginctl list-sessions)"
    grep -q '^rekindle=' /boot/grub/grubenv && fail "GRUB still prefers the old system"
    say "OK the good update is marked good"
    echo "a week of work" >/var/lib/since-update
    next after-back
    json back >$D/back.log || fail "back: $(cat $D/back.log)"
    say "going back by choice"
    sleep 5
    systemctl reboot
    ;;
after-back)
    old_system
    [ -e /var/lib/since-update ] && fail "/var did not go back"
    name=$(json status | grep -o '"name":"[^"]*"' | cut -d\" -f4)
    device=$(json status | grep -o '"device":"[^"]*"' | cut -d\" -f4)
    mount -o subvol="$name" "$device" /mnt || fail "the kept system does not mount: $(json status)"
    grep -q "a week of work" /mnt/var/lib/since-update || fail "what was written since the update is gone"
    umount /mnt
    say "OK went back by choice"
    say "OK what was written since the update is in $name on $device"
    arch good
    update --tonight
    json status | grep -q '"tonight":true' || fail "not waiting for tonight"
    next tonight
    say "shutting down for the night"
    systemctl poweroff
    ;;
tonight)
    new_system
    grep -q '"tonight": *false' /var/lib/rekindle/state.json || fail "still waiting for tonight"
    say "OK installed at shutdown, then powered off"
    json back >$D/back.log || fail "back: $(cat $D/back.log)"
    next cut
    sleep 5
    systemctl reboot
    ;;
cut) # The harness pulls the plug while pacman writes.
    old_system
    arch good
    update --no-restart
    next after-cut
    say "installing, and the power will go"
    systemctl reboot
    ;;
after-cut)
    old_system
    say "OK a power cut while installing left the old system"
    fill_boot
    arch broken
    : >$D/old-entry
    update --no-restart
    next after-full
    say "installing a kernel that will not start, with /boot full"
    systemctl reboot
    ;;
after-full)
    old_system
    grep -q . $D/old-entry || fail "the old entry was never booted"
    rm -f /boot/filler
    want_state went-back
    say "OK went back with no room for the old kernel on /boot"
    # A card on NVIDIA's driver, and a new kernel that would have none.
    mkdir -p /tmp/pci/0000:01:00.0
    echo 0x10de >/tmp/pci/0000:01:00.0/vendor
    echo 0x030000 >/tmp/pci/0000:01:00.0/class
    ln -s ../nvidia /tmp/pci/0000:01:00.0/driver
    mount --bind /tmp/pci /sys/bus/pci/devices || fail "no pretend card"
    arch good
    json check >/dev/null || fail "check: $(json status)"
    json download >/dev/null || fail "download: $(json status)"
    json apply --no-restart >$D/apply.log && fail "accepted a kernel with no NVIDIA module"
    grep -q "NVIDIA driver" $D/apply.log || fail "refused for something else: $(cat $D/apply.log)"
    [ -e /system-update ] && fail "an update is waiting all the same"
    say "OK refused without an NVIDIA module: $(tail -1 $D/apply.log | grep -o '"error":"[^"]*"')"
    say "done"
    systemctl poweroff
    ;;
esac
