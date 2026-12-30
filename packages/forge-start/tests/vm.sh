#!/usr/bin/env bash
# forge-start on a virtual computer like a 2.0.2 one: real GRUB, mkinitcpio,
# Plymouth, btrfs, /boot on FAT, linux and linux-lts, installed with pacman.
# Each kernel is started from the menu up to a login prompt; then undo, broken
# themes and a full /boot. Needs no root; nothing of this computer is changed.
#   tests/vm.sh DIR            pictures in DIR/shots
#   ENCRYPT=1 tests/vm.sh DIR  with an encrypted system disk (shorter run)
# DIR must be new or empty. Packages come from the pacman cache, or are fetched.
set -euo pipefail
PKG="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$PKG/../.."
D=$(realpath -m "${1:?a folder to build in}")
ENCRYPT=${ENCRYPT:-}
KEY=forge12
ROOT_UUID=11111111-2222-3333-4444-555555555555
ESP_UUID=B007-0001

# --------------------------------- Build -----------------------------------
if [[ ${2:-} != inside && ${2:-} != run ]]; then
    mkdir -p "$D"
    [[ -z $(find "$D" -mindepth 1 -maxdepth 1 ! -name cache) ]] || { echo "$D is not empty" >&2; exit 1; }
    mkdir -p "$D"/{cache,pkg,shots,makepkg}
    cp -R "$PKG/." "$D/makepkg/"
    (cd "$D/makepkg" && PKGDEST="$D/pkg" BUILDDIR="$D/makepkg/b" makepkg --nodeps --force >"$D/makepkg.log" 2>&1) ||
        { tail -20 "$D/makepkg.log"; exit 1; }
    unshare -r -m bash "$0" "$D" inside
    exec bash "$0" "$D" run
fi

if [[ $2 == inside ]]; then
    R="$D/root"
    mkdir -p "$R"/{var/lib/pacman,var/log,etc/mkinitcpio.conf.d,boot,dev,proc,sys,run,tmp} "$D/db"
    cat >"$D/fetch.conf" <<CONF
[options]
Architecture = auto
SigLevel = Never
CacheDir = $D/cache
CacheDir = /var/cache/pacman/pkg
[core]
Include = /etc/pacman.d/mirrorlist
[extra]
Include = /etc/pacman.d/mirrorlist
CONF
    # The scripts of packages and mkinitcpio run in the new root: its own /tmp.
    export TMPDIR=/tmp
    fetch() { pacman --config "$D/fetch.conf" --dbpath "$D/db" --logfile /dev/null --disable-sandbox --noconfirm "$@"; }
    fetch -Sy >/dev/null
    want=(base linux linux-lts mkinitcpio btrfs-progs grub plymouth dosfstools cryptsetup efibootmgr pciutils ttf-dejavu)
    fetch -Sw "${want[@]}" >/dev/null
    list=()
    for f in $(fetch -Sp --print-format '%f' "${want[@]}"); do
        [[ -f $D/cache/$f ]] && list+=("$D/cache/$f") || list+=("/var/cache/pacman/pkg/$f")
    done
    cat >"$R/etc/mkinitcpio.conf.d/test.conf" <<CONF
MODULES=(virtio_blk virtio_pci btrfs vfat bochs)
HOOKS=(base udev plymouth modconf keyboard block ${ENCRYPT:+encrypt} btrfs filesystems)
CONF
    mount --rbind /dev "$R/dev"
    mount --rbind /proc "$R/proc"
    mount --rbind /sys "$R/sys"
    mount -t tmpfs tmpfs "$R/tmp"
    printf '[options]\nArchitecture = auto\nSigLevel = Never\nLocalFileSigLevel = Never\n' >"$D/guest-pacman.conf"
    pacman --root "$R" --dbpath "$R/var/lib/pacman" --config "$D/guest-pacman.conf" --cachedir "$D/cache" \
        --logfile "$R/var/log/pacman.log" --disable-sandbox --noconfirm -U "${list[@]}" >"$D/pacstrap.log" 2>&1 ||
        { tail -30 "$D/pacstrap.log"; exit 1; }
    umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"
    test -s "$R/boot/initramfs-linux.img"
    install -m644 "$D/guest-pacman.conf" "$R/etc/pacman.conf"

    # As the setup app of 2.0 leaves a computer (profile/).
    theme="$R/usr/share/plymouth/themes/forge-os"
    mkdir -p "$theme" "$R/usr/share/fonts" "$R/usr/share/backgrounds/forge-os"
    cp "$ROOT"/profile/airootfs/usr/share/plymouth/themes/forge-os/* "$theme/"
    cp -R "$ROOT/profile/airootfs/usr/share/fonts/plus-jakarta-sans" "$R/usr/share/fonts/"
    printf '[Daemon]\nTheme=forge-os\nShowDelay=0\n' >"$R/etc/plymouth/plymouthd.conf"
    # The images must hold that splash.
    mount --rbind /dev "$R/dev"; mount --rbind /proc "$R/proc"; mount --rbind /sys "$R/sys"; mount -t tmpfs tmpfs "$R/tmp"
    chroot "$R" mkinitcpio -P >"$D/mkinitcpio.log" 2>&1 || { tail -30 "$D/mkinitcpio.log"; exit 1; }
    chroot "$R" fc-cache >/dev/null 2>&1 || true
    umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"

    crypt="" rootdev="UUID=$ROOT_UUID"
    if [[ $ENCRYPT ]]; then
        luks=99999999-2222-3333-4444-555555555555
        crypt="cryptdevice=UUID=$luks:root "
        rootdev=/dev/mapper/root
    fi
    sed -e 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=25/' -e 's/nvidia-drm.modeset=1//' \
        -e "s|^GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX=\"${crypt}console=ttyS0 console=tty0 plymouth.ignore-serial-consoles\"|" \
        "$ROOT/profile/airootfs/etc/default/grub" >"$R/etc/default/grub"
    echo 'GRUB_TOP_LEVEL="/boot/vmlinuz-linux"' >>"$R/etc/default/grub"
    cp "$ROOT/profile/airootfs/usr/share/plymouth/themes/forge-os/background.png" "$R/boot/grub-bg.png" 2>/dev/null || true
    printf '#!/bin/sh\nexec tail -n +3 $0\nmenuentry "Windows Boot Manager (on /dev/sda1)" {\n  true\n}\n' >"$R/etc/grub.d/40_custom"

    # The host drives the machine through a shell on its second serial port.
    cat >"$R/usr/local/bin/vmshell" <<'S'
#!/bin/bash
exec <>/dev/ttyS1 >&0 2>&1
stty raw -echo
export HOME=/root TERM=dumb
while :; do echo READY; IFS= read -r -t 2 c && break; done
while :; do
    case $c in READY? | "") ;; *) eval "$c" </dev/null; echo "DONE $?" ;; esac
    IFS= read -r c || break
done
S
    chmod +x "$R/usr/local/bin/vmshell"
    mkdir -p "$R/etc/systemd/system/multi-user.target.wants" "$R/etc/systemd/system/getty.target.wants"
    printf '[Service]\nExecStart=/usr/local/bin/vmshell\nRestart=always\n[Install]\nWantedBy=multi-user.target\n' \
        >"$R/etc/systemd/system/vmshell.service"
    # Holds the splash on the screen long enough for a picture.
    printf '[Unit]\nDefaultDependencies=no\nAfter=plymouth-start.service\nBefore=plymouth-quit.service plymouth-quit-wait.service\n[Service]\nType=oneshot\nExecStart=/usr/bin/sleep 7\n[Install]\nWantedBy=multi-user.target\n' \
        >"$R/etc/systemd/system/vmhold.service"
    ln -s ../vmshell.service ../vmhold.service "$R/etc/systemd/system/multi-user.target.wants/"
    echo vmtest >"$R/etc/hostname"
    : >"$R/etc/machine-id"
    mkdir -p "$R/var/vm"
    cp "$D"/pkg/forge-start-*.pkg.tar.zst "$R/var/vm/forge-start.pkg.tar.zst"
    cp "$ROOT/utils/grub-default-kernel.sh" "$R/var/vm/"
    for f in "${list[@]}"; do [[ ${f##*/} != linux-[0-9]* ]] || cp "$f" "$R/var/vm/linux.pkg.tar.zst"; done
    cat >"$R/etc/fstab" <<FSTAB
$rootdev / btrfs rw,subvol=@ 0 0
$rootdev /home btrfs rw,subvol=@home 0 0
UUID=$ESP_UUID /boot vfat rw 0 2
FSTAB

    pool="$D/pool"
    mkdir -p "$pool/@home"
    mv "$R/boot" "$D/boot"
    mkdir "$R/boot"
    mv "$R" "$pool/@"
    truncate -s 6G "$D/disk.img"
    mkfs.btrfs -q -U $ROOT_UUID -r "$pool" --subvol @ --subvol @home "$D/disk.img"
    if [[ $ENCRYPT ]]; then
        mount -t tmpfs tmpfs /run
        printf %s "$KEY" >"$D/key"
        truncate -s +64M "$D/disk.img"
        cryptsetup reencrypt --encrypt --type luks2 --uuid "$luks" --reduce-device-size 32M --pbkdf pbkdf2 \
            --pbkdf-force-iterations 1000 -q --key-file "$D/key" "$D/disk.img"
    fi

    # A first menu, only to get the machine up; it then installs GRUB itself.
    mkdir -p "$D/esp/EFI/BOOT" "$D/esp/grub"
    cp "$D"/boot/vmlinuz-* "$D"/boot/initramfs-* "$D/esp/"
    cp -R /usr/lib/grub/x86_64-efi "$D/esp/grub/"
    cat >"$D/esp/grub/grub.cfg" <<CFG
set timeout=1
menuentry "Forge" {
    search --no-floppy --fs-uuid --set=root $ESP_UUID
    linux /vmlinuz-linux root=$rootdev ${crypt}rw rootflags=subvol=@ console=ttyS0 console=tty0 plymouth.ignore-serial-consoles quiet splash
    initrd /initramfs-linux.img
}
CFG
    printf 'search --no-floppy --fs-uuid --set=root %s\nset prefix=($root)/grub\nconfigfile $prefix/grub.cfg\n' $ESP_UUID >"$D/embedded.cfg"
    grub-mkstandalone -O x86_64-efi -o "$D/esp/EFI/BOOT/BOOTX64.EFI" "boot/grub/grub.cfg=$D/embedded.cfg"
    truncate -s 700M "$D/esp.img"
    mkfs.fat -F32 -i B0070001 "$D/esp.img" >/dev/null
    MTOOLS_SKIP_CHECK=1 mcopy -s -i "$D/esp.img" "$D"/esp/* ::
    chmod -R u+rwX "$pool"
    rm -rf "${pool:?}" "${D:?}/boot" "${D:?}/esp"
    exit 0
fi

# ---------------------------------- Run ------------------------------------
cp /usr/share/edk2/x64/OVMF_VARS.4m.fd "$D/vars.fd"
for p in mon cmd; do mkfifo "$D/$p.in" "$D/$p.out"; done
: >"$D/console.log"; : >"$D/cmd.log"
cat "$D/mon.out" >/dev/null &
cat "$D/cmd.out" >>"$D/cmd.log" &
qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 1536 -display none -vga std -nic none \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
    -drive if=pflash,format=raw,file="$D/vars.fd" \
    -drive file="$D/esp.img",format=raw,if=virtio -drive file="$D/disk.img",format=raw,if=virtio \
    -monitor "pipe:$D/mon" -serial "file:$D/console.log" -serial "pipe:$D/cmd" &
qemu=$!
trap 'kill $qemu 2>/dev/null || true; jobs -p | xargs -r kill 2>/dev/null || true' EXIT
exec 3>"$D/mon.in" 4>"$D/cmd.in"

passed=0 failed=0
ok() { passed=$((passed + 1)); echo "OK   $*"; }
bad() { failed=$((failed + 1)); echo "FAIL $*"; }
die() { echo "FAIL $*"; tail -30 "$D/console.log"; tail -30 "$D/cmd.log"; shot failure; exit 1; }
mon() { echo "$*" >&3; }
key() { local k; for k in "$@"; do mon "sendkey $k"; sleep 0.5; done; }
shot() { mon "screendump $D/shots/$1.png -f png"; sleep 0.7; }
count() { { grep -ao "$1" "$2" || true; } | wc -l; }
await() { # file pattern count seconds
    local i
    for ((i = 0; i < $4 * 5; i++)); do
        (($(count "$2" "$1") >= $3)) && return 0
        sleep 0.2
    done
    return 1
}
ready=0 logins=0
shell_up() {
    ready=$((ready + 1))
    local i
    for ((i = 0; i < 600; i++)); do
        (($(count '^READY' "$D/cmd.log") >= 1)) && break
        sleep 0.2
    done
    ((i < 600)) || die "no shell in the machine"
    echo "" >&4
    sleep 0.3
}
# g 'command': runs it in the machine; its output in $out, true if it succeeded.
n=0
g() {
    n=$((n + 1))
    echo "echo BEGIN$n; $1" >&4
    local i
    for ((i = 0; i < 1500; i++)); do
        # pacman leaves cursor codes at the start of a line.
        out=$(tr -d '\r' <"$D/cmd.log" | sed 's/\x1b\[[?0-9;]*[a-zA-Z]//g' | sed -n "/^BEGIN$n\$/,\$p")
        grep -q '^DONE ' <<<"$out" && break
        sleep 0.2
    done
    ((i < 1500)) || die "no answer to: $1"
    local rc
    rc=$(sed -n 's/^DONE //p' <<<"$out" | head -1)
    out=$(sed -n "1d; /^DONE /q; p" <<<"$out")
    return "$rc"
}
must() { g "$1" || die "$1 -> $out"; }
check() { # what command-in-the-machine
    if g "$2"; then ok "$1"; else bad "$1: $out"; fi
}

# Restarts and waits for the menu; the countdown is stopped by a key.
restart_to_menu() {
    local r
    r=$(count 'Restarting system' "$D/console.log")
    : >"$D/cmd.log"
    echo "systemctl reboot" >&4
    await "$D/console.log" 'Restarting system' $((r + 1)) 90 || die "did not restart"
    : >"$D/cmd.log"
    sleep "${MENU_WAIT:-5}"
}
# Waits for the start to end in a login prompt; sends the disk password if asked.
to_login() { # picture-name
    logins=$((logins + 1))
    local i
    for ((i = 0; i < 180; i++)); do
        (($(count 'vmtest login:' "$D/console.log") >= logins)) && break
        if ((i == 2)) && [[ -z $ENCRYPT ]]; then sleep 2; shot "$1-splash"; fi
        # The old splash shows no question, so the password is typed blind, and
        # again until it takes.
        if [[ $ENCRYPT ]] && ((i >= 12 && i % 15 == 12)); then
            shot "$1-password"
            key ret
            sleep 2
            key f o r g e 1 2 ret
            sleep 3; shot "$1-splash"
        fi
        sleep 1
    done
    ((i < 180)) || die "no login prompt ($1)"
    logins=$(count 'vmtest login:' "$D/console.log")
    shell_up
}
start_entry() { # picture-name keys...
    local name=$1
    shift
    key "$@"
    to_login "$name"
}
running() { g 'cat /usr/lib/modules/$(uname -r)/pkgbase'; [[ $out == "$1" ]]; }
expect() { if running "$2"; then ok "$1: a login prompt on $2"; else bad "$1: started $out, not $2"; fi; }

SUMS='sha256sum /boot/grub/grub.cfg /etc/plymouth/plymouthd.conf /etc/default/grub; stat -c "%a %n" /etc/grub.d/10_linux; ls /boot/grub'

# ---- the first start: GRUB as the setup app installs it
to_login first
must 'grub-install --target=x86_64-efi --efi-directory=/boot --removable --no-nvram --force 2>&1'
must 'grub-mkconfig -o /boot/grub/grub.cfg 2>&1'
must "{ $SUMS; } >/var/vm/before"

restart_to_menu; key down up; shot 1-menu-before
start_entry before ret
expect "as 2.0.2" linux

# ---- the update
check "the package installs" 'pacman -U --noconfirm /var/vm/forge-start.pkg.tar.zst >/var/vm/install.log 2>&1 || { cat /var/vm/install.log; false; }'
g 'cat /var/vm/install.log'; echo "$out"
check "plain names" 'grep -q "^menuentry .Forge OS (Linux [0-9.]*)." /boot/grub/grub.cfg && grep -q "^menuentry .Forge OS, spare kernel ([0-9.]* LTS)." /boot/grub/grub.cfg'
check "no submenu" '! grep -q "^submenu .Advanced" /boot/grub/grub.cfg'
check "custom.cfg is still read" 'grep -q custom.cfg /boot/grub/grub.cfg'
check "the theme is in the menu" 'grep -q "set theme=.*themes/forge/theme.txt" /boot/grub/grub.cfg'
check "the splash is forge" 'grep -qx Theme=forge /etc/plymouth/plymouthd.conf && lsinitcpio /boot/initramfs-linux-lts.img | grep -q themes/forge/forge.script'
check "/etc/default/grub is untouched" 'grep "default/grub" /var/vm/before | sha256sum --status -c -'
must 'sed -n "s/^\s*menuentry .\([^\x27]*\).*/\1/p" /boot/grub/grub.cfg'; echo "$out"

restart_to_menu; key down up; shot 2-menu
start_entry newest ret
expect "first entry" linux
restart_to_menu; key down; shot 3-menu-spare
start_entry spare ret
expect "second entry" linux-lts

if [[ -z $ENCRYPT ]]; then
    # ---- a default saved before the names, and Rekindle's and the script's choice
    must 'cp /etc/default/grub /var/vm/default; sed -i "s/^GRUB_DEFAULT=.*/GRUB_DEFAULT=saved/" /etc/default/grub && grub-mkconfig -o /boot/grub/grub.cfg 2>&1'
    must "grub-editenv /boot/grub/grubenv set 'saved_entry=gnulinux-advanced-$ROOT_UUID>gnulinux-linux-lts-advanced-$ROOT_UUID'"
    MENU_WAIT=1 restart_to_menu; to_login saved
    expect "a default saved under Advanced options" linux-lts
    must 'cp /var/vm/default /etc/default/grub; grub-editenv /boot/grub/grubenv unset saved_entry'
    check "grub-default-kernel.sh lts" 'bash /var/vm/grub-default-kernel.sh lts 2>&1'
    echo "$out"
    check "the chosen kernel is first and named" 'grep -m1 "^menuentry" /boot/grub/grub.cfg | grep -q "Forge OS (Linux [0-9.]* LTS)"'
    MENU_WAIT=1 restart_to_menu; to_login toplevel
    expect "GRUB_TOP_LEVEL, started by the countdown" linux-lts
    must 'bash /var/vm/grub-default-kernel.sh linux 2>&1'

    # ---- a kernel update renames by itself
    check "a kernel package renames the menu by itself" 'sed -i "s/Forge OS (Linux [0-9.]*)/stale/" /boot/grub/grub.cfg && pacman -U --noconfirm /var/vm/linux.pkg.tar.zst >/var/vm/kernel.log 2>&1 && grep -q "Naming the kernels" /var/vm/kernel.log && grep -q "^menuentry .Forge OS (Linux [0-9.]*)." /boot/grub/grub.cfg || { cat /var/vm/kernel.log; false; }'

    # ---- broken themes: a menu that starts every entry
    must 'cp -R /boot/grub/themes/forge /var/vm/theme'
    broken() { # name command
        must "$2"
        # Nobody at the keyboard: GRUB's "press any key" goes on by itself, and
        # the countdown after it.
        MENU_WAIT=1 restart_to_menu; to_login "broken-$1-alone"
        expect "theme $1, with nobody there" linux
        restart_to_menu; shot "broken-$1-a"; key down up; sleep 1; key down up; shot "broken-$1"
        start_entry "broken-$1-newest" ret
        expect "theme $1, first entry" linux
        restart_to_menu; key down up; sleep 1
        start_entry "broken-$1-spare" down ret
        expect "theme $1, second entry" linux-lts
        must 'rm -rf /boot/grub/themes/forge; cp -R /var/vm/theme /boot/grub/themes/forge; sync'
    }
    broken gone 'rm -rf /boot/grub/themes/forge; sync'
    broken garbage 'head -c 3000 /dev/urandom >/boot/grub/themes/forge/theme.txt; sync'
    broken no-picture 'rm /boot/grub/themes/forge/scene.jpg; sync'
    broken bad-files 'for f in /boot/grub/themes/forge/*.pf2 /boot/grub/themes/forge/*.png /boot/grub/themes/forge/*.jpg; do echo junk >"$f"; done; sync'
fi

# ---- undo
check "undo" 'forge-start undo 2>&1'
check "every file as before" "{ $SUMS; } | diff /var/vm/before -"
restart_to_menu; key down up; shot 4-menu-undone
start_entry undone-newest ret
expect "undone, first entry" linux
restart_to_menu; key down; key ret; sleep 1; shot 5-menu-undone-advanced
# In GRUB's Advanced options: linux, then linux-lts.
start_entry undone-spare down ret
expect "undone, spare under Advanced options" linux-lts

if [[ -z $ENCRYPT ]]; then
    # ---- redo, then removing the package
    check "redo" 'forge-start redo 2>&1 && grep -q "Forge OS, spare" /boot/grub/grub.cfg'
    check "removing the package" 'pacman -R --noconfirm forge-start >/var/vm/remove.log 2>&1 || { cat /var/vm/remove.log; false; }'
    check "every file as before, again" "{ $SUMS; } | diff /var/vm/before -"
    check "GRUB's script is on" 'test -x /etc/grub.d/10_linux'

    # ---- a full /boot
    must 'free=$(df -Pk /boot | awk "NR==2 {print \$4}"); dd if=/dev/zero of=/boot/filler bs=1K count=$((free - 900)) status=none; sync; df -h /boot'
    echo "$out"
    check "the package installs on a full /boot" 'pacman -U --noconfirm /var/vm/forge-start.pkg.tar.zst >/var/vm/full.log 2>&1'
    g 'cat /var/vm/full.log'; echo "$out"
    check "no theme there" '! test -e /boot/grub/themes/forge'
    check "the splash and images are the old ones" 'grep -qx Theme=forge-os /etc/plymouth/plymouthd.conf && lsinitcpio /boot/initramfs-linux.img | grep -q themes/forge-os/'
    restart_to_menu; key down up; shot 6-menu-full-boot
    start_entry full-newest ret
    expect "full /boot, first entry" linux
    restart_to_menu; key down
    start_entry full-spare ret
    expect "full /boot, second entry" linux-lts
fi

echo "forge-start vm${ENCRYPT:+ (encrypted)}: $passed passed, $failed failed"
: >"$D/cmd.log"; echo "systemctl poweroff" >&4
for _ in $(seq 60); do kill -0 $qemu 2>/dev/null || break; sleep 1; done
((failed == 0))
