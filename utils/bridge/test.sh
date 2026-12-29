#!/usr/bin/env bash
# The whole way in a virtual machine: bridge, undo, update to 2.0 from a local
# feed signed with a test key, a power cut while pacman writes, the update
# again, three failed starts and the automatic way back, the update once more,
# going back by choice. The machine has this computer's package records (and the
# real files of Forge's own parts), real btrfs, GRUB and systemd. Nothing runs
# on this computer but builds and qemu; there are no stand-ins to lose.
#
#   safe utils/bridge/test.sh PACKAGES-OF-2.0 [NEW-FOLDER]
#
# Needs apps/rekindle/vm/run.sh, KVM, and no other virtual machine running.
set -Eeuo pipefail
shopt -s nullglob
trap 'echo "test.sh: failed at line $LINENO: $BASH_COMMAND" >&2' ERR
export LC_ALL=C.UTF-8

SELF="$(readlink -f "$0")"
B="$(dirname "$SELF")"
REPO="$(cd "$B/../.." && pwd)"
APP="$REPO/apps/rekindle"
die() { echo "test.sh: $*" >&2; exit 1; }
# The sandbox hides this computer's systemd and D-Bus.
[[ ${FORGE_SANDBOX:-} == 1 ]] || die "run it as: ~/.local/share/forge-sandbox/safe utils/bridge/test.sh ..."

ROOT_UUID=11111111-2222-3333-4444-555555555555
ESP_UUID=B007-0001

# ---------------------------------------------- in a user namespace: packages ---
if [[ ${1:-} == base ]]; then
    export TMPDIR=/tmp
    D=$2 R=$2/root
    mkdir -p "$R"/{var/lib/pacman,var/log,etc/mkinitcpio.conf.d,boot,dev,proc,sys,run,tmp} "$D"/{cache,db}
    printf '[options]\nArchitecture = auto\nSigLevel = Never\nCacheDir = %s/cache\nCacheDir = /var/cache/pacman/pkg\n[core]\nInclude = /etc/pacman.d/mirrorlist\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n' "$D" >"$D/fetch.conf"
    fetch() { pacman --config "$D/fetch.conf" --dbpath "$D/db" --logfile /dev/null --disable-sandbox --noconfirm "$@"; }
    fetch -Sy >/dev/null
    want=(base linux-lts mkinitcpio btrfs-progs grub polkit libnotify fakeroot curl sudo sdl3 jsoncpp sqlite)
    # (the last three: what firebrand-daemon, which the machine starts, links)
    fetch -Sw "${want[@]}" >/dev/null
    files=()
    while read -r f; do
        [[ -f $D/cache/$f ]] && files+=("$D/cache/$f") || files+=("/var/cache/pacman/pkg/$f")
    done < <(fetch -Sp --print-format '%f' "${want[@]}")
    cat >"$R/etc/mkinitcpio.conf.d/test.conf" <<'CONF'
MODULES=(virtio_blk virtio_pci btrfs vfat)
HOOKS=(base udev modconf block btrfs filesystems)
CONF
    mount --rbind /dev "$R/dev"
    mount --rbind /proc "$R/proc"
    mount --rbind /sys "$R/sys"
    mount -t tmpfs tmpfs "$R/tmp"
    printf '[options]\nArchitecture = auto\nSigLevel = Never\n' >"$D/strap.conf"
    pacman --root "$R" --dbpath "$R/var/lib/pacman" --config "$D/strap.conf" --cachedir "$D/cache" \
        --logfile "$R/var/log/pacman.log" --disable-sandbox --noconfirm -U "${files[@]}" >"$D/pacstrap.log" 2>&1 ||
        { tail -30 "$D/pacstrap.log"; exit 1; }
    umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"
    test -s "$R/boot/initramfs-linux-lts.img" || { grep -B3 ERROR "$D/pacstrap.log"; exit 1; }

    # This computer's package records, for everything not really installed.
    have=" $(pacman --dbpath "$R/var/lib/pacman" -Qq | tr '\n' ' ') "
    while read -r name version; do
        [[ $have == *" $name "* ]] || cp -r "/var/lib/pacman/local/$name-$version" "$R/var/lib/pacman/local/"
    done < <(pacman -Q)
    # Real files: every file of Forge's that no package has, and Forge's packages.
    declare -A owned=()
    while read -r _ p; do owned[$p]=1; done < <(pacman -Ql)
    {
        find /usr /etc \( -ipath '*forge*' -o -ipath '*meniscus*' -o -name gamemode.ini \) ! -type d \
            ! -path '*/node_modules/*' 2>/dev/null | while IFS= read -r f; do
            [[ -n ${owned[$f]:-} || (! -r $f && ! -L $f) ]] || echo "${f#/}"
        done || true # find cannot look everywhere
        for p in $(pacman -Qq | grep -xE 'forge-.*|meniscus'); do
            pacman -Qlq "$p" | sed -n 's,^/\(.*[^/]\)$,\1,p'
        done
    } | sort -u >"$D/desktop-files"
    tar -C / --no-recursion -cf - -T "$D/desktop-files" | tar -xpf - --no-same-owner -C "$R"
    echo "real packages and $(wc -l <"$D/desktop-files") files of this computer"
    exit 0
fi

# ------------------------------------------------ in a user namespace: disks ---
if [[ ${1:-} == disks ]]; then
    D=$2 R=$2/root
    cat >"$R/etc/fstab" <<FSTAB
UUID=$ROOT_UUID / btrfs rw,subvol=@ 0 0
UUID=$ROOT_UUID /home btrfs rw,subvol=@home 0 0
UUID=$ROOT_UUID /var/log btrfs rw,subvol=@log 0 0
UUID=$ROOT_UUID /var/cache btrfs rw,subvol=@cache 0 0
UUID=$ESP_UUID /boot vfat rw 0 2
FSTAB
    pool="$D/pool"
    mkdir -p "$pool"/{@home,@snapshots}
    mv "$R/boot" "$D/boot"
    mkdir "$R/boot"
    mv "$R/var/log" "$pool/@log"
    mv "$R/var/cache" "$pool/@cache"
    mkdir "$R/var/log" "$R/var/cache"
    mv "$R" "$pool/@"
    truncate -s 14G "$D/disk.img"
    mkfs.btrfs -q -U $ROOT_UUID -r "$pool" --subvol @ --subvol @home --subvol @log --subvol @cache --subvol @snapshots "$D/disk.img"
    mkdir -p "$D/esp/EFI/BOOT" "$D/esp/grub"
    cp -r /usr/lib/grub/x86_64-efi "$D/esp/grub/"
    cp "$D"/boot/vmlinuz-linux-lts "$D"/boot/initramfs-linux-lts.img "$D/esp/"
    cat >"$D/esp/grub/grub.cfg" <<CFG
set default=0
set timeout=1
serial --unit=0 --speed=115200
terminal_input serial
terminal_output serial
menuentry "Forge" {
    search --no-floppy --fs-uuid --set=root $ESP_UUID
    linux /vmlinuz-linux-lts root=UUID=$ROOT_UUID rw rootflags=subvol=@ console=ttyS0 loglevel=4 systemd.mask=serial-getty@ttyS0.service
    initrd /initramfs-linux-lts.img
}
if [ -f \$prefix/custom.cfg ]; then source \$prefix/custom.cfg; fi
CFG
    printf 'search --no-floppy --fs-uuid --set=root %s\nset prefix=($root)/grub\nconfigfile $prefix/grub.cfg\n' $ESP_UUID >"$D/embedded.cfg"
    grub-mkstandalone -O x86_64-efi -o "$D/esp/EFI/BOOT/BOOTX64.EFI" "boot/grub/grub.cfg=$D/embedded.cfg"
    truncate -s 1022M "$D/esp.img"
    mkfs.fat -F32 -i B0070001 "$D/esp.img" >/dev/null
    MTOOLS_SKIP_CHECK=1 mcopy -s -i "$D/esp.img" "$D"/esp/* ::
    exit 0
fi

# ------------------------------------------------------------------- the run ---
PKGS="$(realpath "${1:?the folder with the built 2.0 packages}")"
mkdir -p "$REPO/de/target/tmp-bridge"
# Every run has a folder of its own, and holds a lock in it while it lasts.
D="${2:-$(mktemp -d "$REPO/de/target/tmp-bridge/vm.XXXXXX")}"
D="$(realpath -m "$D")"
mkdir -p "$D"
exec 9>"$D/lock"
flock -n 9 || die "$D is in use"
[[ -z $(ls -A "$D" | grep -vx 'lock\|run.log') ]] || die "$D is not empty"
[[ -f $APP/vm/run.sh && -f $PKGS/SHA256SUMS ]] || die "apps/rekindle/vm/run.sh or the packages are missing"
echo "run folder: $D"
CARGO="$REPO/de/target/tmp-bridge/cargo"

echo "== the programs (from the working tree)"
cargo build -q --release --locked --bins --manifest-path "$APP/Cargo.toml" --target-dir "$CARGO/shipped"
cargo build -q --release --locked --features release,test-hooks --bin rekindle --bin rekindle-release \
    --manifest-path "$APP/Cargo.toml" --target-dir "$CARGO/test"
tool="$CARGO/test/release/rekindle-release"
# The client alone may take its feed over plain http; the root part is the one that ships.
mkdir -p "$D/bin" "$D/key/keys" "$D/feed/releases/download/feed" "$D/pkgs20" "$D/rekindle20"
cp "$CARGO/shipped/release/rekindle-root" "$CARGO/test/release/rekindle" "$D/bin/"

echo "== the machine's system"
unshare -r -m bash "$SELF" base "$D"
R="$D/root"

echo "== the bridge, built as the user would"
port=$((20000 + RANDOM % 20000))
echo "http://10.0.2.2:$port/releases/download" >"$D/key/feed"
export REKINDLE_KEY_PASSWORD=throwaway-test-key
"$tool" keygen "$D/secret.key" "$D/key/keys/forge.pub" >/dev/null
FORGE_ROOT="$R" FORGE_BRIDGE_OUT="$D/bridge" FORGE_BRIDGE_DATA="$D/key" FORGE_BRIDGE_REKINDLE="$D/bin" \
    "$B/make-bridge.sh" >"$D/make-bridge.log" 2>&1 || { tail -20 "$D/make-bridge.log"; exit 1; }

echo "== release.sh 2.0 --min-from 1.9, signed with the test key"
cp "$PKGS"/*.pkg.tar.zst "$D/pkgs20/"
# The updater of 2.0 as it is in the working tree now.
rm "$D"/pkgs20/rekindle-*.pkg.tar.zst
cp -r "$APP"/{PKGBUILD,data} "$D/rekindle20/"
sed -i '/^build() {/,/^}/d; /^check() {/,/^}/d; s,local out=build/cargo/release,local out='"$CARGO/shipped/release"',' "$D/rekindle20/PKGBUILD"
(cd "$D/rekindle20" && FORGE_VERSION=2.0 PKGDEST="$D/pkgs20" BUILDDIR="$D/rekindle20/work" makepkg --nodeps --force) >"$D/rekindle20.log" 2>&1 ||
    { tail -20 "$D/rekindle20.log"; exit 1; }
# Hearth carries the home folder step: the working tree's, not the built one.
hearth=("$D"/pkgs20/hearth-*.pkg.tar.zst)
unshare -r bash -c 'set -e; mkdir "$1"; bsdtar -xpf "$2" -C "$1"; install -m755 "$3" "$1/usr/lib/hearth/forge-home-2"
    cd "$1"; bsdtar --zstd -cf "$2" .[A-Z]* *' _ "$D/hearth20" "${hearth[0]}" "$REPO/de/session/forge-home-2"
rm -rf "${D:?}/hearth20"
names=$(sed -n '/^all=(/,/)/p' "$REPO/utils/build-forge-2.sh" | sed 's/^all=(//; s/).*//' | tr '\n' ' ')
FORGE_RELEASE_PREBUILT="$D/pkgs20" FORGE_RELEASE_PACKAGES="$names" FORGE_RELEASE_OUT="$D/rel" \
    "$REPO/utils/release.sh" 2.0 --min-from 1.9 --dry-run --without-library-check \
    --key "$D/secret.key" --public "$D/key/keys/forge.pub" >"$D/release.log" 2>&1 || { tail -20 "$D/release.log"; exit 1; }
new="$D/rel/2.0"
mkdir -p "$D/feed/releases/download/v2.0"
cp "$new"/*.pkg.tar.zst "$new/forge-os.db" "$new"/release.json* "$D/feed/releases/download/v2.0/"
cp "$new"/channel-stable.json* "$D/feed/releases/download/feed/"

echo "== \"Arch\" as this computer knows it: its databases, and the files the update will ask for"
A="$R/var/log/vmtest/arch"
mkdir -p "$A/files" "$D/ask/sync" "$D/fetched"
ln -s "$R/var/lib/pacman/local" "$D/ask/local"
cp /var/lib/pacman/sync/*.db "$D/ask/sync/"
cp "$new/forge-os.db" "$D/ask/sync/forge-os.db"
{
    sed -n '/^\[options\]/,/^\[[^o]/p' /etc/pacman.conf | grep -v '^\[[^o]\|SigLevel'
    printf 'SigLevel = Never\nLocalFileSigLevel = Never\n'
} >"$D/options"
{
    cat "$D/options"
    printf '\n[forge-os]\nServer = file://%s\n' "$new"
    for repo in $(pacman-conf --repo-list); do
        printf '\n[%s]\n' "$repo"
        pacman-conf --repo="$repo" Server | sed 's/^/Server = /'
    done
} >"$D/ask.conf"
# shellcheck disable=SC2086
pacman --config "$D/ask.conf" --dbpath "$D/ask" --logfile /dev/null --noconfirm --print-format '%r %n %l' -Sup $names >"$D/coming"
while read -r repo name url; do
    [[ $repo != forge-os && $url == *://* ]] || continue
    f=${url##*/}
    f=${f//%2B/+}
    f=${f//%3A/:}
    if [[ $url == file://* ]]; then cp "${url#file://}" "$A/files/$f"
    elif [[ -f /var/cache/pacman/pkg/$f ]]; then cp "/var/cache/pacman/pkg/$f" "$A/files/"
    # The mirrors may have moved on since this computer last looked.
    else curl -fsSL -o "$A/files/$f" "$url" || curl -fsSL -o "$A/files/$f" "https://archive.archlinux.org/packages/${name:0:1}/$name/$f"; fi
done <"$D/coming"
echo "$(wc -l <"$D/coming") packages coming, $(ls "$A/files" | wc -l) of them not Forge's"
cp "$D/options" "$R/etc/pacman.conf"
for repo in $(pacman-conf --repo-list); do
    mkdir -p "$A/$repo"
    cp "/var/lib/pacman/sync/$repo.db" "$A/$repo/"
    for f in "$A"/files/*; do ln -s "../files/${f##*/}" "$A/$repo/"; done
    printf '\n[%s]\nServer = file:///var/log/vmtest/arch/%s\n' "$repo" "$repo" >>"$R/etc/pacman.conf"
done

echo "== the test script and the disks"
mkdir -p "$R/srv/forge/utils/bridge" "$R/srv/forge/de/target/bridge"
cp "$B/install-bridge.sh" "$R/srv/forge/utils/bridge/"
cp -r "$D/bridge/pkgs" "$R/srv/forge/de/target/bridge/"
printf '%s\n' $names >"$R/srv/forge/names"
install -Dm755 "$B/test-guest.sh" "$R/usr/local/bin/vmtest"
mkdir -p "$R"/etc/systemd/system/{graphical,multi-user}.target.wants "$R/etc/systemd/network" "$R/etc/sudoers.d"
echo 'tester ALL=(ALL) NOPASSWD: ALL' >"$R/etc/sudoers.d/tester"
cat >"$R/etc/systemd/system/vmtest.service" <<'UNIT'
[Unit]
After=multi-user.target rekindle-watch.service network-online.target systemd-user-sessions.service
Wants=network-online.target

[Service]
Type=exec
ExecStart=/usr/local/bin/vmtest

[Install]
WantedBy=graphical.target
UNIT
ln -s ../vmtest.service "$R/etc/systemd/system/graphical.target.wants/"
ln -sf /usr/lib/systemd/system/graphical.target "$R/etc/systemd/system/default.target"
ln -sf /usr/lib/systemd/system/systemd-networkd.service "$R/etc/systemd/system/multi-user.target.wants/"
printf '[Match]\nName=en*\n[Network]\nDHCP=yes\n' >"$R/etc/systemd/network/20-wired.network"
echo vmtest >"$R/etc/hostname"
[[ -e $R/etc/machine-id ]] || : >"$R/etc/machine-id"
unshare -r -m bash "$SELF" disks "$D"
# The disk images hold it all now; its read-only folders would stop a later rm.
chmod -R u+rwX "${D:?}/pool" 2>/dev/null || true
rm -rf "${D:?}/pool" 2>/dev/null || true

echo "== the machine"
VM_LIMIT=${VM_LIMIT:-2400} bash "$APP/vm/run.sh" "$D" "$port"
# It passed (a failed run stops above): only the logs of this run stay.
rm -rf "${D:?}/boot" "${D:?}/cache" "${D:?}/db" "${D:?}/ask" "${D:?}/fetched" "${D:?}/bridge" \
    "${D:?}/rel" "${D:?}/feed" "${D:?}/pkgs20" "${D:?}/rekindle20" "${D:?}/esp" "${D:?}/disk.img" "${D:?}/esp.img"
echo "passed; logs in $D"
