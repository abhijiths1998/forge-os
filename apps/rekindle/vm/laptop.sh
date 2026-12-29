#!/usr/bin/env bash
# A test machine like a laptop on Forge 2.0.1, which the published Rekindle
# updates: the released rekindle, forge-groups and forge-keyring packages, three
# kernels with LTS the default, a driver built for LTS only, /boot on its own FAT
# partition, btrfs as the setup app lays it out, and a chosen clean-up.
#   vm/laptop.sh build DIR OLD NEW NEXT KEYTOOL KEYS
#       OLD: the released packages; NEW: rekindle and forge-groups of the version
#       under test; NEXT: a later rekindle; KEYTOOL: rekindle-release; KEYS: a
#       folder with secret.key and public.pub (the packages under test trust it
#       and look for their feed at https://10.0.2.2:8443)
#   vm/laptop.sh run DIR SCENARIO FROM
#       FROM "new" is the machine as built, anything else the disks an earlier
#       run of that name left. SCENARIO: setup A B C D1 D2 D3 E F (laptop-guest.sh).
set -euo pipefail
APP="$(cd "$(dirname "$0")/.." && pwd)"
PORT=8443
cmd=${1:?build or run}
D=$(realpath -m "${2:?a folder}")

if [[ $cmd == run ]]; then
    name=${3:?a scenario} from=${4:?new or an earlier scenario}
    R="$D/run/$name"
    mkdir -p "$R"
    base="$D/run/$from"
    [[ $from != new ]] || base="$D"
    cp --sparse=always "$base/esp.img" "$base/disk.img" "$R/"
    cp /usr/share/edk2/x64/OVMF_VARS.4m.fd "$R/vars.fd"
    [[ $from == new || ! -f $base/vars.fd ]] || cp "$base/vars.fd" "$R/vars.fd"
    feed="$D/feed"
    [[ $name != F ]] || feed="$D/feed-next"
    # The answers are whole files, headers included (s_server -HTTP): one client
    # at a time, the others wait.
    www="$R/www"
    (cd "$feed" && find . -type f) | while read -r f; do
        mkdir -p "$www/$(dirname "$f")"
        { printf 'HTTP/1.0 200 OK\r\nContent-Length: %s\r\nConnection: close\r\n\r\n' "$(stat -c %s "$feed/$f")"; cat "$feed/$f"; } >"$www/$f"
    done
    # SHARED_FEED: machines side by side use one that is already running.
    tls=""
    if [[ -z ${SHARED_FEED:-} ]]; then
        (cd "$www" && exec openssl s_server -quiet -HTTP -accept 127.0.0.1:$PORT -cert "$D/tls/server.crt" -key "$D/tls/server.key") \
            </dev/null >"$R/tls.log" 2>&1 &
        tls=$!
    fi
    qemu=""
    trap 'kill $tls $qemu 2>/dev/null || true' EXIT

    log="$R/serial.log"
    : >"$log"
    : >"$R/boot.log"
    mkdir -p "$R/shots"
    rm -f "$R/monitor.in" "$R/monitor.out"
    mkfifo "$R/monitor.in" "$R/monitor.out"
    start() {
        cat "$R/monitor.out" >/dev/null &
        qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 2048 -display none -vga std -monitor "pipe:$R/monitor" \
            -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
            -drive if=pflash,format=raw,file="$R/vars.fd" \
            -drive file="$R/esp.img",format=raw,if=virtio -drive file="$R/disk.img",format=raw,if=virtio \
            -fw_cfg name=opt/vmtest/scenario,string="$name" -fw_cfg name=opt/vmtest/script,file="$APP/vm/laptop-guest.sh" \
            -nic user,model=virtio-net-pci -serial "file:$R/boot.log" &
        qemu=$!
    }
    quiet=0 size=0 boots=1 shot=0
    start
    deadline=$((SECONDS + ${VM_LIMIT:-1800}))
    while ((SECONDS < deadline)); do
        sleep 1
        now=$(stat -c %s "$R/boot.log" 2>/dev/null || echo 0)
        if ((now == size)); then quiet=$((quiet + 1)); else quiet=0 size=$now; fi
        # Pictures while an update installs, one every two seconds.
        if ((SECONDS % 2 == 0 && shot < 90)) && grep -aq "installing now" "$R/boot.log" && kill -0 "$qemu" 2>/dev/null; then
            printf 'screendump %s/shots/%03d.png -f png\n' "$R" $((++shot)) >"$R/monitor.in"
        fi
        again=""
        if ! kill -0 "$qemu" 2>/dev/null; then
            grep -aqE "VMTEST (FAIL|done)" "$R/boot.log" && break
            again="the machine powered off"
        elif ((quiet > ${PATIENCE:-420})) || { ((quiet > 15)) && grep -aq "Kernel panic" "$R/boot.log"; }; then
            again="quiet for $quiet seconds$(grep -ao "Kernel panic[^\r]*" "$R/boot.log" | head -1 | sed "s/^/ after /"): somebody pulls the plug"
        fi
        if [[ -n $again ]]; then
            kill -9 "$qemu" 2>/dev/null || true
            wait "$qemu" 2>/dev/null || true
            cat "$R/boot.log" >>"$log"
            echo "HARNESS $again" | tee -a "$log"
            : >"$R/boot.log"
            ((++boots < 14)) || break
            sleep 1
            quiet=0 size=0
            start
        fi
    done
    cat "$R/boot.log" >>"$log"
    grep -a -E "VMTEST|HARNESS" "$log" | tr -d '\r'
    grep -aq "VMTEST done" "$log"
    exit
fi

[[ $cmd == build ]] || exit 2
OLD=$(realpath "$3") NEW=$(realpath "$4") NEXT=$(realpath "$5") tool=$(realpath "$6") KEYS=$(realpath "$7")
if [[ ${8:-} != inside ]]; then
    mkdir -p "$D"
    exec unshare -r -m bash "$0" build "$D" "$OLD" "$NEW" "$NEXT" "$tool" "$KEYS" inside
fi
export TMPDIR=/tmp
mkdir -p "$D"/{cache,pkg,db,tls}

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
fetch() { pacman --config "$D/fetch.conf" --dbpath "$D/db" --logfile /dev/null --disable-sandbox --noconfirm "$@"; }
fetch -Sy >/dev/null
wanted=(base linux linux-lts mkinitcpio btrfs-progs grub polkit libnotify fakeroot dosfstools dkms plymouth ttf-dejavu
    patch jq curl libarchive)
fetch -Sw "${wanted[@]}" >/dev/null
locate() { # name of a package file
    [[ -f $D/cache/$1 ]] && echo "$D/cache/$1" || echo "/var/cache/pacman/pkg/$1"
}
file_of() { locate "$(fetch -Sp --print-format '%f' "$1" | tail -1)"; }

stand() { # name version into [depends...]
    local w n=$1 v=$2 to=$3 d top
    shift 3
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    [[ -d $D/pkg/content/$n ]] && cp -a "$D/pkg/content/$n/." "$w/" || { mkdir -p "$w/usr/share/$n" && echo "$n $v" >"$w/usr/share/$n/x"; }
    {
        printf 'pkgname = %s\npkgbase = %s\npkgver = %s\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\n' "$n" "$n" "$v"
        for d in "$@"; do echo "depend = $d"; done
    } >"$w/.PKGINFO"
    top=("$w"/*)
    mkdir -p "$to"
    bsdtar --zstd -cf "$to/$n-$v-any.pkg.tar.zst" -C "$w" .PKGINFO "${top[@]##*/}"
}
repackage() { # package name version into
    local w base top
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    bsdtar -xf "$1" -C "$w"
    rm -f "${w:?}/.MTREE" "${w:?}/.BUILDINFO" "${w:?}/.INSTALL"
    if [[ $2 == linux-zen ]]; then
        rm -rf "${w:?}/usr/share" "${w:?}/etc"
        for base in "$w"/usr/lib/modules/*; do
            echo linux-zen >"$base/pkgbase"
            mv "$base" "$base-zen"
        done
        sed -i '/^provides = /d' "$w/.PKGINFO"
    fi
    sed -i "s/^pkgname = .*/pkgname = $2/; s/^pkgbase = .*/pkgbase = $2/; s/^pkgver = .*/pkgver = $3/; /^conflict = /d; /^replaces = /d" "$w/.PKGINFO"
    top=("$w"/*)
    mkdir -p "$4"
    bsdtar --zstd -cf "$4/$2-$3-x86_64.pkg.tar.zst" -C "$w" .PKGINFO "${top[@]##*/}"
}
release_in() { bsdtar -tf "$1" | sed -n 's,^usr/lib/modules/\([^/]*\)/pkgbase$,\1,p'; }
headers() { # base release version into
    mkdir -p "$D/pkg/content/$1-headers/usr/lib/modules/$2/build/include"
    echo stand-in >"$D/pkg/content/$1-headers/usr/lib/modules/$2/build/include/stand-in"
    stand "$1-headers" "$3" "$4"
    rm -rf "${D:?}/pkg/content/$1-headers"
}

real_linux=$(file_of linux) real_lts=$(file_of linux-lts)
linux_release=$(release_in "$real_linux") lts_release=$(release_in "$real_lts")
version_of() { bsdtar -xOf "$1" .PKGINFO | sed -n 's/^pkgver = //p'; }
linux_version=$(version_of "$real_linux") lts_version=$(version_of "$real_lts")

old="$D/pkg/old" arch="$D/pkg/arch" later="$D/pkg/arch-later"
rm -rf "${D:?}/pkg" "${D:?}/root" "${D:?}/pool"
mkdir -p "$old" "$arch" "$later"
# Kernels: "linux" and Zen get a later version from Arch, as they will.
repackage "$real_linux" linux 7.0.0-1 "$old"
cp "$real_lts" "$old/"
repackage "$real_lts" linux-zen 7.0.0.zen1-1 "$old"
cp "$real_linux" "$arch/"
repackage "$real_lts" linux-zen 7.0.1.zen1-1 "$arch"
cp "$real_lts" "$arch/"
headers linux "$linux_release" 7.0.0-1 "$old"
headers linux "$linux_release" "$linux_version" "$arch"
headers linux-lts "$lts_release" "$lts_version" "$old"
headers linux-lts "$lts_release" "$lts_version" "$arch"
headers linux-zen "$lts_release-zen" 7.0.0.zen1-1 "$old"
headers linux-zen "$lts_release-zen" 7.0.1.zen1-1 "$arch"

# Drivers. NVIDIA's compiles for LTS; for anything newer only with the fix that
# forge-groups brings (the real files the fix changes, from this computer).
one=$(bsdtar -tf "$real_lts" | grep -m1 '\.ko\.zst$')
s="$D/pkg/content/nvidia-open-dkms/usr/src/nvidia-610.57.04"
mkdir -p "$s/kernel-open/nvidia"
for f in kernel-open/conftest.sh kernel-open/nvidia/nvidia.Kbuild kernel-open/nvidia/os-interface.c; do
    cp "/usr/src/nvidia-610.57.04/$f" "$s/$f"
done
bsdtar -xOf "$real_lts" "$one" | zstd -dc >"$s/real"
printf 'PACKAGE_NAME=nvidia\nPACKAGE_VERSION=610.57.04\nBUILT_MODULE_NAME[0]=nvidia\nDEST_MODULE_LOCATION[0]=/kernel/drivers/video\nSTRIP[0]=no\nAUTOINSTALL=yes\nMAKE[0]="sh make.sh ${kernelver}"\nCLEAN=true\n' >"$s/dkms.conf"
added=$(sed -n 's/^+\([^+].*[a-z_]\{6,\}.*\)$/\1/p' "$APP/../../packages/forge-groups/nvidia"/*.patch |
    while IFS= read -r line; do
        grep -qxF -- "$line" "$s"/kernel-open/nvidia/os-interface.c || { echo "$line"; break; }
    done)
[[ -n $added ]]
printf '%s\n' "$added" >"$s/fixed-line"
cat >"$s/make.sh" <<'MAKE'
case $1 in
*-lts) ;;
*)
    grep -rqxF -f fixed-line kernel-open || { echo "error: implicit declaration of function (kernel $1 needs the fix)"; exit 2; }
    [ ! -e /etc/vmtest-break-nvidia ] || { echo "error: this driver does not compile for $1"; exit 2; }
    ;;
esac
cp real nvidia.ko
MAKE
x="$D/pkg/content/hid-xpadneo-dkms/usr/src/hid-xpadneo-v0.10.6"
mkdir -p "$x"
cp "$s/real" "$x/real"
printf 'PACKAGE_NAME=hid-xpadneo\nPACKAGE_VERSION=v0.10.6\nBUILT_MODULE_NAME[0]=hid-xpadneo\nDEST_MODULE_LOCATION[0]=/kernel/drivers/hid\nSTRIP[0]=no\nAUTOINSTALL=yes\nMAKE[0]="cp real hid-xpadneo.ko"\nCLEAN=true\n' >"$x/dkms.conf"

stand nvidia-open-dkms 610.57.04-1 "$old"
stand nvidia-utils 610.57.04-1 "$old"
stand nvidia-settings 610.57.04-1 "$old"
stand hid-xpadneo-dkms 0.10.6-1 "$old"
stand opencl-nvidia 610.57.04-1 "$old"
stand ollama 0.40.26-1 "$old"
stand cccl 3.2-1 "$old"
stand cuda 13.5.1-1 "$old" cccl opencl-nvidia
stand ollama-cuda 0.40.26-1 "$old" ollama cuda
stand ollama-vulkan 0.40.26-1 "$arch" ollama
stand arch-thing 1-1 "$old"
stand arch-thing 1-2 "$arch"
stand arch-thing 1-3 "$later"
stand hearth 1.0-1 "$old"
stand hearth 1.0-2 "$D/pkg/new-hearth"
stand hearth 1.0-3 "$D/pkg/next-hearth"
for a in "$arch" "$later"; do
    [[ $a == "$arch" ]] || cp "$arch"/{linux,ollama}*.pkg.tar.zst "$a/"
    repo-add --quiet "$a/core.db.tar.gz" "$a"/*.pkg.tar.zst >/dev/null
done

# The feeds: 2.0.2, and in a second folder 2.0.3 after it.
release() { # feed version serial previous packages...
    local feed=$1 v=$2 serial=$3 prev=$4 dir
    shift 4
    dir="$feed/releases/download/v$v"
    mkdir -p "$dir" "$feed/releases/download/feed"
    cp "$@" "$dir/"
    repo-add --quiet "$dir/forge-os.db.tar.gz" "$dir"/*.pkg.tar.zst >/dev/null
    cp --remove-destination "$dir/forge-os.db.tar.gz" "$dir/forge-os.db"
    rm -f "${dir:?}"/forge-os.db.tar.gz* "${dir:?}"/forge-os.files*
    for f in "$dir"/*.pkg.tar.zst; do bsdtar -xOf "$f" .PKGINFO | sed -n "s/^pkgname = \(.*\)/\1 hash-$v/p"; done >"$D/built"
    : >"$D/keep"
    echo "Test: Forge $v for the test machine." >"$D/notes"
    "$tool" manifest "$dir" "version=$v" min-from=2.0 "tag=v$v" "notes=$D/notes" optional= live= \
        "previous=$prev" "built=$D/built" "keep=$D/keep"
    REKINDLE_KEY_PASSWORD= "$tool" sign "$KEYS/secret.key" "$dir/release.json"
    "$tool" channel "$feed/releases/download/feed" stable "$serial" 30 "v$v" "$dir/release.json" /dev/null ""
    REKINDLE_KEY_PASSWORD= "$tool" sign "$KEYS/secret.key" "$feed/releases/download/feed/channel-stable.json"
}
rm -rf "${D:?}/feed" "${D:?}/feed-next"
release "$D/feed" 2.0.2 100 - "$NEW"/*.pkg.tar.zst "$OLD"/forge-keyring-*.pkg.tar.zst "$D"/pkg/new-hearth/*.zst
release "$D/feed-next" 2.0.3 200 - "$NEXT"/rekindle-*.pkg.tar.zst "$NEW"/forge-groups-*.pkg.tar.zst \
    "$OLD"/forge-keyring-*.pkg.tar.zst "$D"/pkg/next-hearth/*.zst

openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=vm test CA" -keyout "$D/tls/ca.key" -out "$D/tls/ca.crt" \
    -addext basicConstraints=critical,CA:TRUE 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=10.0.2.2" -keyout "$D/tls/server.key" -out "$D/tls/server.csr" 2>/dev/null
openssl x509 -req -in "$D/tls/server.csr" -CA "$D/tls/ca.crt" -CAkey "$D/tls/ca.key" -CAcreateserial -days 30 \
    -extfile <(echo "subjectAltName=IP:10.0.2.2") -out "$D/tls/server.crt" 2>/dev/null

# The root.
R="$D/root"
mkdir -p "$R"/{var/lib/pacman,var/log,etc/mkinitcpio.conf.d,boot,dev,proc,sys,run,tmp}
# The laptop's hooks, but no autodetect: the images must suit the test machine.
cat >"$R/etc/mkinitcpio.conf.d/test.conf" <<'CONF'
MODULES=(virtio_blk virtio_pci btrfs vfat bochs)
HOOKS=(base systemd microcode modconf kms keyboard sd-vconsole block filesystems fsck)
CONF
echo "KEYMAP=us" >"$R/etc/vconsole.conf"
others=()
for f in $(fetch -Sp --print-format '%f' "${wanted[@]}"); do
    case $f in linux-[0-9]* | linux-lts-[0-9]*) continue ;; esac
    others+=("$(locate "$f")")
done
mount --rbind /dev "$R/dev"
mount --rbind /proc "$R/proc"
mount --rbind /sys "$R/sys"
mount -t tmpfs tmpfs "$R/tmp"
printf '[options]\nArchitecture = auto\nSigLevel = Never\nLocalFileSigLevel = Never\n\n[core]\nServer = file:///var/log/vmtest/arch\n' >"$D/guest-pacman.conf"
in_root() { pacman --root "$R" --dbpath "$R/var/lib/pacman" --config "$D/guest-pacman.conf" --cachedir "$D/cache" \
    --logfile "$R/var/log/pacman.log" --disable-sandbox --noconfirm "$@"; }
# The released Forge packages, as they were published.
in_root -U "${others[@]}" "$old"/*.pkg.tar.zst "$OLD"/{rekindle,forge-groups,forge-keyring}-*.pkg.tar.zst \
    >"$D/pacstrap.log" 2>&1 || { tail -30 "$D/pacstrap.log"; exit 1; }
install -Dm644 "$D/tls/ca.crt" "$R/etc/ca-certificates/trust-source/anchors/vmtest.crt"
chroot "$R" /usr/bin/update-ca-trust
umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"
test -s "$R/boot/initramfs-linux.img"
# The laptop's pacman.conf, as far as it matters.
{
    printf '[options]\nArchitecture = auto\nSigLevel = Never\nLocalFileSigLevel = Never\n'
    printf 'IgnorePkg = nvidia-open-dkms nvidia-utils lib32-nvidia-utils opencl-nvidia nvidia-settings flutter-bin xorg-server xorg-server-common xf86-input-libinput\n\n'
    printf '[forge-os]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/forge-mirrorlist\n\n'
    printf '[core]\nServer = file:///var/log/vmtest/arch\n'
} >"$R/etc/pacman.conf"

# The released client, pointed at the test feed and key: data, not the program.
install -m644 "$KEYS/public.pub" "$R/usr/share/rekindle/keys/forge.pub"
echo "https://10.0.2.2:$PORT/releases/download" >"$R/usr/share/rekindle/feed"
mkdir -p "$R/etc/polkit-1/rules.d"
# Stands in for the typed password; pkexec and the policy are the real ones.
cat >"$R/etc/polkit-1/rules.d/10-vmtest.rules" <<'RULES'
polkit.addRule(function(action, subject) {
    if (action.id == "org.forgeos.rekindle.apply" && subject.user == "me") {
        polkit.log("vmtest allows " + action.id + " for " + subject.user);
        return polkit.Result.YES;
    }
});
RULES
theme="$R/usr/share/plymouth/themes/forge-os"
mkdir -p "$theme"
cp "$APP/../../profile/airootfs/usr/share/plymouth/themes/forge-os"/* "$theme/"
cp "$APP/tests/common/forge-os.script.2026-10" "$theme/forge-os.script"
printf '[Daemon]\nTheme=forge-os\nShowDelay=0\n' >"$R/etc/plymouth/plymouthd.conf"
# The script itself comes from the harness at every start (laptop-guest.sh).
mkdir -p "$R/usr/local/bin"
printf '#!/bin/sh\nmodprobe qemu_fw_cfg\n# A real file: bash does not read a script well from sysfs.\ncat /sys/firmware/qemu_fw_cfg/by_name/opt/vmtest/script/raw >/run/vmtest.$$\nexec bash /run/vmtest.$$ "$@"\n' >"$R/usr/local/bin/vmtest"
chmod 755 "$R/usr/local/bin/vmtest"
mkdir -p "$R"/etc/systemd/system/{graphical,multi-user,system-update}.target.wants "$R/etc/systemd/network" "$R/var/log/vmtest"
cp -a "$arch" "$R/var/log/vmtest/arch"
cp -a "$later" "$R/var/log/vmtest/arch-later"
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
cat >"$R/etc/systemd/system/vmtest-card.service" <<'UNIT'
[Unit]
DefaultDependencies=no
After=local-fs.target systemd-udev-trigger.service
Before=rekindle-update.service rekindle-watch.service sysinit.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/vmtest card

[Install]
WantedBy=sysinit.target
UNIT
cat >"$R/etc/systemd/system/vmtest-update.service" <<'UNIT'
[Unit]
DefaultDependencies=no
After=local-fs.target

[Service]
Type=simple
ExecStart=/usr/local/bin/vmtest during-update
UNIT
mkdir -p "$R/etc/systemd/system/sysinit.target.wants"
ln -s ../vmtest-card.service "$R/etc/systemd/system/sysinit.target.wants/"
ln -s ../vmtest.service "$R/etc/systemd/system/graphical.target.wants/"
ln -s ../vmtest-update.service "$R/etc/systemd/system/system-update.target.wants/"
ln -sf /usr/lib/systemd/system/graphical.target "$R/etc/systemd/system/default.target"
ln -sf /usr/lib/systemd/system/systemd-networkd.service "$R/etc/systemd/system/multi-user.target.wants/"
printf '[Match]\nName=en*\n[Network]\nDHCP=yes\n' >"$R/etc/systemd/network/20-wired.network"
echo vmtest >"$R/etc/hostname"
: >"$R/etc/machine-id"

# The disks, with the laptop's subvolumes and a 1 GB /boot of its own.
ROOT_UUID=11111111-2222-3333-4444-555555555555
ESP_UUID=B007-0001
cat >"$R/etc/fstab" <<FSTAB
UUID=$ROOT_UUID / btrfs rw,compress=zstd:1,subvol=@ 0 0
UUID=$ROOT_UUID /home btrfs rw,compress=zstd:1,subvol=@home 0 0
UUID=$ROOT_UUID /var/log btrfs rw,compress=zstd:1,subvol=@log 0 0
UUID=$ROOT_UUID /var/cache btrfs rw,compress=zstd:1,subvol=@cache 0 0
UUID=$ROOT_UUID /.snapshots btrfs rw,compress=zstd:1,subvol=@snapshots 0 0
UUID=$ESP_UUID /boot vfat rw,fmask=0077,dmask=0077 0 2
FSTAB
pool="$D/pool"
mkdir -p "$pool"/{@home,@snapshots} "$R/.snapshots"
rm -rf "${D:?}/boot"
mv "$R/boot" "$D/boot"
mkdir "$R/boot"
mv "$R/var/log" "$pool/@log"
mv "$R/var/cache" "$pool/@cache"
mkdir "$R/var/log" "$R/var/cache"
mv "$R" "$pool/@"
rm -f "$D/disk.img" "$D/esp.img"
truncate -s 12G "$D/disk.img"
mkfs.btrfs -q -U $ROOT_UUID -r "$pool" --subvol @ --subvol @home --subvol @log --subvol @cache --subvol @snapshots "$D/disk.img"

rm -rf "${D:?}/esp"
mkdir -p "$D/esp/EFI/BOOT" "$D/esp/grub"
cp -r /usr/lib/grub/x86_64-efi "$D/esp/grub/"
cp "$D"/boot/vmlinuz-* "$D"/boot/initramfs-* "$D/esp/"
# Only for the first start; "setup" then has grub-mkconfig write the real one.
cat >"$D/esp/grub/grub.cfg" <<CFG
set default=0
set timeout=1
serial --unit=0 --speed=115200
terminal_input serial
terminal_output serial
menuentry "Forge" {
    search --no-floppy --fs-uuid --set=root $ESP_UUID
    linux /vmlinuz-linux-lts root=UUID=$ROOT_UUID rw rootflags=subvol=@ console=ttyS0 systemd.mask=serial-getty@ttyS0.service
    initrd /initramfs-linux-lts.img
}
CFG
printf 'search --no-floppy --fs-uuid --set=root %s\nset prefix=($root)/grub\nconfigfile $prefix/grub.cfg\n' $ESP_UUID >"$D/embedded.cfg"
grub-mkstandalone -O x86_64-efi -o "$D/esp/EFI/BOOT/BOOTX64.EFI" "boot/grub/grub.cfg=$D/embedded.cfg"
truncate -s 1G "$D/esp.img"
mkfs.fat -F32 -i B0070001 "$D/esp.img" >/dev/null
MTOOLS_SKIP_CHECK=1 mcopy -s -i "$D/esp.img" "$D"/esp/* ::
grep -c . "$D/pacstrap.log"
grep -E "dkms|error" "$D/pacstrap.log" | head -20
echo "built: $D"
