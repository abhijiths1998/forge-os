#!/usr/bin/env bash
# Makes the login screen's test machine: Arch with greetd, SDDM, this build of
# hearth-comp and forge-login, booted by qemu from its kernel. No root; packages
# go into the machine's own folder only. Its session is a stand-in that says who
# it is and draws Hearth for a few seconds. Then: vm/run.sh DIR
#   vm/build.sh DIR HEARTH-COMP     DIR must be new, or hold only a cache/
#   vm/build.sh DIR HEARTH-COMP     again: a fresh disk with this build's files
set -euo pipefail
PKG="$(cd "$(dirname "$0")/.." && pwd)"
D=$(realpath -m "${1:?a folder to build in}")
COMP=$(realpath "${2:?a built hearth-comp}")
if [[ ${3:-} != inside ]]; then
    mkdir -p "$D/cache" "$D/db"
    [[ -e $D/root ]] || cp -r /var/lib/pacman/sync "$D/db/"
    exec unshare -r -m bash "$0" "$D" "$COMP" inside
fi
export TMPDIR=/tmp
R="$D/root"
if [[ ! -e $R/boot/initramfs-linux.img ]]; then
mkdir -p "$R"/{var/lib/pacman,var/log,etc,dev,proc,sys,run,tmp}
cp -r "$D/db/sync" "$R/var/lib/pacman/"
printf '[options]\nArchitecture = auto\nSigLevel = Never\n[core]\nInclude = /etc/pacman.d/mirrorlist\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n' >"$D/pacman.conf"
mkdir -p "$R/etc/mkinitcpio.conf.d"
printf 'MODULES=(virtio_blk virtio_pci ext4 bochs virtio_gpu)\nHOOKS=(base udev modconf block filesystems)\n' >"$R/etc/mkinitcpio.conf.d/test.conf"
mount --rbind /dev "$R/dev"
mount --rbind /proc "$R/proc"
mount --rbind /sys "$R/sys"
mount -t tmpfs tmpfs "$R/tmp"
pacman --root "$R" --dbpath "$R/var/lib/pacman" --config "$D/pacman.conf" --cachedir "$D/cache" \
    --cachedir /var/cache/pacman/pkg --logfile "$R/var/log/pacman.log" --disable-sandbox --noconfirm -S \
    base linux mkinitcpio greetd greetd-agreety sddm mesa libglvnd seatd libinput libxkbcommon libdisplay-info \
    libdrm wayland pam polkit ttf-dejavu >"$D/pacstrap.log" 2>&1 || { tail -30 "$D/pacstrap.log"; exit 1; }
umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"
test -s "$R/boot/initramfs-linux.img"
cp "$R/boot/vmlinuz-linux" "$R/boot/initramfs-linux.img" "$D/"
fi

# What the hearth package would bring.
install -m755 "$COMP" "$R/usr/bin/hearth-comp"
strip "$R/usr/bin/hearth-comp"
install -Dm755 "$PKG/vm/session.sh" "$R/usr/bin/hearth-session"
install -Dm644 "$PKG/../../de/session/hearth.desktop" "$R/usr/share/wayland-sessions/hearth.desktop"
install -d "$R/usr/share/wallpapers" "$R/usr/share/fonts/plus-jakarta-sans"
cp -r "$PKG/../../de/session/wallpapers/ForgeStillWater" "$R/usr/share/wallpapers/"
cp /usr/share/fonts/plus-jakarta-sans/PlusJakartaSans-Variable.ttf "$R/usr/share/fonts/plus-jakarta-sans/" 2>/dev/null || true
# forge-login, as its PKGBUILD lays it out.
(
    rm -rf "${R:?}/usr/lib/systemd/user/hearth-session.target.wants"
    pkgdir="$R" startdir="$PKG"
    # shellcheck source=/dev/null
    source "$PKG/PKGBUILD"
    package
)

install -m755 "$PKG/vm/guest.sh" "$R/usr/local/bin/vmtest"
cat >"$R/etc/systemd/system/vmtest.service" <<'UNIT'
[Unit]
After=systemd-user-sessions.service systemd-logind.service

[Service]
Type=exec
ExecStart=/usr/local/bin/vmtest

[Install]
WantedBy=graphical.target
UNIT
mkdir -p "$R/etc/systemd/system/graphical.target.wants"
ln -sf ../vmtest.service "$R/etc/systemd/system/graphical.target.wants/"
ln -sf /usr/lib/systemd/system/graphical.target "$R/etc/systemd/system/default.target"
ln -sf /usr/lib/systemd/system/sddm.service "$R/etc/systemd/system/display-manager.service"
echo vmtest >"$R/etc/hostname"
: >"$R/etc/machine-id"
echo '/dev/vda / ext4 rw 0 1' >"$R/etc/fstab"
rm -f "$D/disk.img"
truncate -s 6G "$D/disk.img"
mkfs.ext4 -q -d "$R" "$D/disk.img"
echo "built: $D"
