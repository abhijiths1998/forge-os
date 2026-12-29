#!/bin/bash
# Runs in the test machine of vm/laptop.sh at every start. The scenario comes
# from the harness; the step is kept in /var/log/vmtest, which going back does
# not turn back. vmtest-update.service runs "during-update" at the restart screen.
export HOME=/root
D=/var/log/vmtest
modprobe qemu_fw_cfg 2>/dev/null
S=$(cat /sys/firmware/qemu_fw_cfg/by_name/opt/vmtest/scenario/raw 2>/dev/null)
exec >/dev/ttyS0 2>&1
# The laptop's graphics card, which the machine has not: on NVIDIA's driver.
if [ "${1:-}" = card ]; then
    mkdir -p /run/pci/0000:7f:00.0
    for d in /sys/bus/pci/devices/*; do ln -sfn "$(readlink -f "$d")" "/run/pci/${d##*/}"; done
    echo 0x10de >/run/pci/0000:7f:00.0/vendor
    echo 0x030000 >/run/pci/0000:7f:00.0/class
    ln -sfn ../../../bus/pci/drivers/nvidia /run/pci/0000:7f:00.0/driver
    mount --bind /run/pci /sys/bus/pci/devices
    exit
fi
say() { echo "VMTEST $*"; }
powercut() {
    say "POWER CUT $*"
    touch "$D/cut-$S"
    sleep 0.2
    echo 1 >/proc/sys/kernel/sysrq
    echo b >/proc/sysrq-trigger
}

if [ "${1:-}" = during-update ]; then
    say "installing now: the update is running on kernel $(uname -r), root $(findmnt -nvo FSROOT /)"
    [ -e "$D/cut-$S" ] && exit 0
    case $S in
    D1) want='upgraded hearth ' ;;
    D3) want="running '70-dkms" ;;
    *) exit 0 ;;
    esac
    was=$(wc -l </var/log/pacman.log)
    while :; do
        tail -n +$((was + 1)) /var/log/pacman.log | grep -qF "$want" && break
        sleep 0.02
    done
    tail -3 /var/log/pacman.log
    powercut "during the install, at: $want"
fi

sub=$(findmnt -nvo FSROOT /)
kernel=$(uname -r)
step=$(cat "$D/step-$S" 2>/dev/null || echo start)
say "[$S] up: root $sub kernel $kernel step $step $(tr ' ' '\n' </proc/cmdline | grep BOOT_IMAGE)"
next() { echo "$1" >"$D/step-$S"; sync; }
state() { say "state: $(cat /var/lib/rekindle/state.json 2>/dev/null | tr -d '\n ' | sed 's/"packages":\[[^]]*\],*//')"; }
evidence() {
    state
    say "card: $(cat /sys/bus/pci/devices/0000:7f:00.0/vendor 2>/dev/null) driver $(readlink /sys/bus/pci/devices/0000:7f:00.0/driver)"
    say "packages: $(pacman -Q rekindle forge-groups hearth linux linux-lts linux-zen ollama-vulkan ollama-cuda cuda 2>/dev/null | tr '\n' ' ')"
    say "menu: $(grep -oE '^\s*linux\s+\S+' /boot/grub/grub.cfg | awk '{print $2}' | tr '\n' ' ')"
    say "grub: $(grep -E '^GRUB_(TOP_LEVEL|DEFAULT)=' /etc/default/grub | tr '\n' ' ') grubenv: $(grub-editenv /boot/grub/grubenv list 2>/dev/null | tr '\n' ' ')"
    say "dkms: $(dkms status 2>/dev/null | tr '\n' ';')"
    say "choices: root=$(cat /var/lib/rekindle/choices.json 2>/dev/null | tr -d '\n ') cleanup=$(cat /var/lib/rekindle/cleanup.json 2>/dev/null | tr -d '\n ')"
    say "/boot: $(df --output=used,avail -BM /boot | tail -1) leftover lock: $(ls /var/lib/pacman/db.lck 2>/dev/null)"
}
fail() {
    say "FAIL $*"
    evidence
    tail -60 /var/log/rekindle.log 2>/dev/null
    journalctl -b -n 60 --no-pager -u rekindle-watch -u rekindle-update -u polkit
    sync
    systemctl poweroff
    exit 0
}
done_() {
    say "done"
    sync
    systemctl poweroff
    exit 0
}
[ "$sub" = /@ ] || { say "[$S] started from the old entry ($sub); the watch service takes it from here"; exit 0; }
sleep 8
me() { runuser -u me -- env HOME=/home/me "$@"; }
json() { me rekindle --json "$@"; }
status() {
    say "status: $(json status | jq -c '{state, installed, version: .available.version, bytes: .available.download_bytes, system_packages: .available.system_packages, message, note, percent, line, choices: .choices, cleanup, back: .back_version}')"
}
client() { json "$@" >"$D/client.log" 2>&1 || fail "rekindle $*: $(cat "$D/client.log")"; }
log_in() {
    systemctl mask --runtime autovt@tty2.service getty@tty2.service
    systemd-run --unit=someone -p PAMName=login -p User=me -p TTYPath=/dev/tty2 -p StandardInput=tty \
        -E XDG_SESSION_TYPE=wayland -E XDG_SESSION_CLASS=user -E XDG_SEAT=seat0 -E XDG_VTNR=2 sleep 900
    timeout 20 chvt 2 || say "chvt did not return"
}
wait_good() {
    for _ in $(seq 60); do
        grep -q '"phase": *"good"' /var/lib/rekindle/state.json && break
        sleep 3
    done
    grep -q '"phase": *"good"' /var/lib/rekindle/state.json || fail "not marked good: $(loginctl list-sessions)"
    say "OK marked good after login"
}
first() { grep -m1 -oE '/vmlinuz-[^ 	]+' /boot/grub/grub.cfg; }
lts_in_menu() { grep -q vmlinuz-linux-lts /boot/grub/grub.cfg || fail "LTS is not in the start menu"; }
# What the update said, hooks in the order they ran.
hooks() {
    say "hooks, as pacman ran them: $(awk -v t="${1:-0}" '/running .*\.hook/' /var/log/pacman.log | tail -14 | grep -oE "'[^']+'" | tr '\n' ' ')"
    grep -E "==> (dkms install|WARNING|ERROR)|Bad return|newest kernel|kernel that starts|restart screen|Removed:|LTS|NVIDIA" /var/log/rekindle.log |
        grep -v firmware | tail -14 | sed 's/^/VMTEST log: /'
}
# Check, download, apply: what the Updates page of 2.0.1 does.
update() {
    client check
    status
    client download
    client apply --no-restart
    status
    json status | grep -q '"state":"needs-restart"' || fail "not ready to restart: $(cat "$D/client.log")"
    next updating
    say "installing now: restarting into the update"
    systemctl reboot
    exit 0
}
# The hooks of rekindle 2.0.0-2 are the only Forge ones on the disk before.
before() {
    [ "$(cat /usr/lib/modules/"$kernel"/pkgbase)" = linux-lts ] || fail "not on LTS before the update: $kernel"
    say "before: $(pacman -Q rekindle forge-groups hearth linux linux-lts linux-zen | tr '\n' ' ') version $(cat /usr/share/rekindle/version)"
}

case $S:$step in
setup:start)
    sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=2/' /etc/default/grub
    cat >>/etc/default/grub <<'GRUB'
GRUB_DEFAULT=0
GRUB_DISTRIBUTOR="forge-os"
GRUB_CMDLINE_LINUX_DEFAULT="quiet nvidia-drm.modeset=1 splash plymouth.ignore-serial-consoles"
GRUB_CMDLINE_LINUX="console=tty0 console=ttyS0 systemd.mask=serial-getty@ttyS0.service loglevel=4"
GRUB_TIMEOUT_STYLE=menu
GRUB_TERMINAL_INPUT=serial
GRUB_TERMINAL_OUTPUT=serial
GRUB_SERIAL_COMMAND="serial --unit=0 --speed=115200"
GRUB_DISABLE_RECOVERY=true
GRUB_TOP_LEVEL="/boot/vmlinuz-linux-lts"
GRUB
    grub-mkconfig -o /boot/grub/grub.cfg >"$D/mkconfig.log" 2>&1 || fail "$(cat "$D/mkconfig.log")"
    useradd -m -G wheel me || fail "no user"
    install -d -o me -g me /home/me/.config /home/me/.config/rekindle
    echo '{"newest_kernel": true, "remove": ["linux-zen", "linux-zen-headers", "ollama-cuda", "cuda", "cccl"]}' >/home/me/.config/rekindle/choices.json
    echo '{"look":"daily","download":true,"early":false}' >/home/me/.config/rekindle/settings.json
    chown -R me:me /home/me/.config
    pacman -D --asdeps ollama opencl-nvidia cccl cuda >/dev/null || fail "install reasons"
    next booted
    say "as the laptop is: restarting into GRUB's own menu"
    systemctl reboot
    ;;
setup:booted)
    before
    evidence
    done_
    ;;

A:start | C:start | D1:start | D2:start | D3:start | E:start)
    before
    mkdir -p /etc/pacman.d/hooks
    case $S in
    C)
        # A start-up image of linux's that is no image: it does not start.
        printf '[Trigger]\nOperation = Upgrade\nType = Package\nTarget = rekindle\n\n[Action]\nWhen = PostTransaction\nExec = /usr/bin/sh -c "head -c 3M /dev/urandom >/boot/initramfs-linux.img; echo vmtest broke the start-up image of linux"\n' >/etc/pacman.d/hooks/zz-vmtest-break.hook
        ;;
    D2)
        # The power goes just after Zen's files went, pacman's lock still held.
        printf '[Trigger]\nOperation = Remove\nType = Package\nTarget = linux-zen\n\n[Action]\nWhen = PostTransaction\nExec = /usr/local/bin/vmtest-cut\n' >/etc/pacman.d/hooks/zz-vmtest-cut.hook
        printf '#!/bin/sh\n[ -e %s/cut-D2 ] && exit 0\necho "VMTEST POWER CUT during the clean-up removal" >/dev/ttyS0\ntouch %s/cut-D2\nsync\necho 1 >/proc/sys/kernel/sysrq\necho b >/proc/sysrq-trigger\n' "$D" "$D" >/usr/local/bin/vmtest-cut
        chmod +x /usr/local/bin/vmtest-cut
        ;;
    E) touch /etc/vmtest-break-nvidia ;;
    esac
    sync
    update
    ;;

A:updating | D2:updating)
    evidence
    hooks
    [ "$(pacman -Qq rekindle && pacman -Q rekindle | cut -d' ' -f2)" != 2.0.0-2 ] || fail "not updated"
    case $kernel in *-lts) fail "the first normal start is on LTS: $kernel" ;; esac
    [ "$(first)" = /vmlinuz-linux ] || fail "first in the menu is $(first)"
    lts_in_menu
    say "OK the first start after the update is on linux $kernel"
    next good
    log_in
    wait_good
    ;&
A:good | D2:good)
    [ "$step" = good ] && { log_in; wait_good; }
    for _ in $(seq 40); do
        # The start menu comes last.
        pacman -Qq cuda >/dev/null 2>&1 || pacman -Qq linux-zen >/dev/null 2>&1 || grep -q vmlinuz-linux-zen /boot/grub/grub.cfg || break
        say "waiting for the clean-up: $(cat /var/lib/rekindle/cleanup.json 2>/dev/null | tr -d '\n ')"
        sleep 5
    done
    sleep 8
    evidence
    status
    say "watch, this start: $(journalctl -b -u rekindle-watch --no-pager -o cat | grep -E "lock|Removed|clean-up" | tr "\n" " ")"
    for p in cuda cccl ollama-cuda linux-zen linux-zen-headers; do
        pacman -Qq $p >/dev/null 2>&1 && fail "$p is still there: $(journalctl -b -u rekindle-watch --no-pager | tail -20)"
    done
    for p in ollama ollama-vulkan opencl-nvidia linux linux-lts; do pacman -Qq $p >/dev/null || fail "$p is gone"; done
    [ "$(first)" = /vmlinuz-linux ] || fail "first is $(first)"
    grep -q vmlinuz-linux-zen /boot/grub/grub.cfg && fail "Zen is still in the start menu"
    lts_in_menu
    say "OK cleaned up, LTS still in the menu"
    done_
    ;;

B:start)
    status
    # "back" restarts by itself.
    next back
    say "going back"
    client back
    sleep 60
    fail "no restart"
    ;;
B:back | C:updating | D1:updating | D3:updating)
    # Whatever brought it here, this must be 2.0.1 again, started by LTS. (In D
    # an update that was cut may also have been finished.)
    log_in
    sleep 45
    evidence
    hooks
    status
    case $kernel in *-lts) ;; *) fail "not on LTS: $kernel" ;; esac
    pacman -Q rekindle | grep -q ' 2.0.0-2$' || fail "not the old rekindle"
    pacman -Q hearth | grep -q ' 1.0-1$' || fail "not the old packages"
    [ "$(first)" = /vmlinuz-linux-lts ] || fail "first is $(first)"
    [ -e /system-update ] && fail "an update is still waiting"
    say "OK the computer is on Forge 2.0.1 again, on $kernel; choices file of the user: $(cat /home/me/.config/rekindle/choices.json 2>/dev/null)"
    done_
    ;;

E:updating)
    evidence
    hooks
    log_in
    wait_good
    sleep 30
    evidence
    status
    case $kernel in *-lts) ;; *) fail "not on LTS: $kernel" ;; esac
    pacman -Q hearth | grep -q ' 1.0-2$' || fail "the rest of the update is not there"
    pacman -Q rekindle | grep -q ' 2.0.0-3$' || fail "rekindle not updated"
    [ "$(first)" = /vmlinuz-linux-lts ] || fail "first is $(first)"
    grep -q '"phase": *"good"' /var/lib/rekindle/state.json || fail "not good"
    say "OK the driver failed for linux, LTS stays the default, nothing went back"
    done_
    ;;

F:start)
    log_in
    # Something of the clean-up's list is back, so the page has a choice to offer.
    mkdir -p /tmp/cccl/usr/share/cccl
    echo x >/tmp/cccl/usr/share/cccl/x
    printf 'pkgname = cccl\npkgbase = cccl\npkgver = 3.2-1\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\n' >/tmp/cccl/.PKGINFO
    bsdtar --zstd -cf /tmp/cccl-3.2-1-any.pkg.tar.zst -C /tmp/cccl .PKGINFO usr
    pacman -U --noconfirm /tmp/cccl-3.2-1-any.pkg.tar.zst >/dev/null || fail "cccl"

    status
    say "choose: $(json choose remove on; json choose kernel on; json status | jq -c .choices)"
    say "before: chosen.json=$(cat /home/me/.config/rekindle/chosen.json 2>/dev/null | tr -d '\n ')"
    client check
    status
    next updating
    say "sessions: $(loginctl list-sessions --no-legend | tr '\n' ';') display=$(loginctl show-user me -p Display --value) $(for i in $(loginctl show-user me -p Sessions --value); do loginctl show-session "$i" -p Id -p State -p Class -p Leader -p Scope | tr '\n' ' '; done)"
    say "someone: $(systemctl show someone.service -p ActiveState -p SubState -p Result | tr '\n' ' ') $(journalctl -b -u someone.service -u systemd-logind --no-pager -o cat | tail -12 | tr '\n' '|')"
    say "installing now: one click"
    # As the Updates page does, from the person's own service manager: runuser
    # opens a session of its own, which is over when it returns.
    me env XDG_RUNTIME_DIR="/run/user/$(id -u me)" systemd-run --user --quiet --collect --wait --pipe -p KillMode=process \
        rekindle --json update >"$D/click.log" 2>&1 || fail "update: $(cat "$D/click.log")"
    seen=""
    for _ in $(seq 300); do
        now=$(json status)
        line=$(echo "$now" | jq -c '{state, line, percent, message, note}')

        [ "$line" = "$seen" ] || say "page: $line"
        seen=$line
        echo "$now" | grep -Eq '"state":"(failed|refused)"' && fail "stopped: $now"
        sleep 1
    done
    fail "no restart"
    ;;
F:updating)
    evidence
    hooks
    pacman -Q rekindle | grep -q ' 2.0.0-4$' || fail "not 2.0.3"
    log_in
    wait_good
    sleep 15
    evidence
    status
    say "the password step: $(journalctl -u polkit --no-pager | grep -c 'vmtest allows') decisions by the rule"
    for _ in $(seq 40); do pacman -Qq cccl >/dev/null 2>&1 || break; sleep 3; done
    say "the choice made on the page: cccl $(pacman -Qq cccl 2>/dev/null || echo removed), root=$(tr -d '\n ' </var/lib/rekindle/choices.json)"
    pacman -Qq cccl >/dev/null 2>&1 && fail "the choice was not carried out"

    # Arch alone moves on; the timer's full look, as if a week had gone by.
    rm -rf $D/arch && cp -a $D/arch-later $D/arch
    st=/home/me/.local/state/rekindle/state.json
    sed -i -E 's/"(checked|fetched)": *[0-9]+/"\1":0/g' $st
    say "scheduled: $(me rekindle check --scheduled 2>&1)"
    status
    say "mine: $(tr -d '\n ' <$st | grep -oE '"(checked|fetched|told)":[0-9]+' | tr '\n' ' ')"
    # A newer Arch the same week is not fetched again.
    say "scheduled again: $(me rekindle check --scheduled 2>&1)"
    status
    say "OK second update done"
    done_
    ;;
*) fail "no such step $S:$step" ;;
esac
