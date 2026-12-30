#!/usr/bin/env bash
# Makes the test machine's two disks: an EFI partition with GRUB (mounted at
# /boot) and a btrfs with the subvolumes the setup app makes. Needs no root;
# packages come from the computer's pacman cache, or are downloaded.
# "Old" is linux-lts repackaged as linux, "new" is linux: two real kernels.
#   vm/build.sh DIR PORT      then  vm/run.sh DIR PORT
# SCENARIO=soname makes the machine for an Arch update that would take a library
# away from a Forge program, instead of the one for going back. SCENARIO=dkms
# makes one with three kernels and a driver that builds for the running one only.
# SCENARIO=cleanup makes one with linux-lts, linux and a stand-in Zen and CUDA,
# for the clean-up that an update does.
# SCENARIO=repo: the signed [forge-os] repository beside Rekindle. SCENARIO=click:
# "Update", once, from click to the new version. SCENARIO=screen makes one with
# Plymouth, Forge's theme and a driver that takes a while to build: run.sh takes
# pictures of the restart screen into DIR/shots.
# SCENARIO=real: a computer as 2.0.2 left it (its Rekindle, GRUB menu and splash,
# [forge-os], SDDM, linux and linux-lts) that takes Rekindle, forge-start and the
# real forge-login from the feed, with the power cut twice in forge-start's hook
# and twice while the login screen is switched; then going back. It needs
# HEARTH_COMP, a built hearth-comp for the new version.
# DIR must be new or empty.
set -euo pipefail
APP="$(cd "$(dirname "$0")/.." && pwd)"
D=$(realpath -m "${1:?a folder to build in}")
PORT=${2:?a port for the feed}
if [[ ${3:-} != inside ]]; then
    mkdir -p "$D"
    [[ -z $(ls -A "$D" | grep -v '^cache$') ]] || { echo "$D is not empty" >&2; exit 1; }
    mkdir -p "$D/cache"
    cargo build --release --locked --manifest-path "$APP/Cargo.toml" --target-dir "$APP/build/cargo"
    cargo build --locked --features release,test-hooks --bin rekindle-release \
        --manifest-path "$APP/Cargo.toml" --target-dir "$APP/build/cargo"
    # The client alone may take its feed over plain http: the test feed has no
    # certificate. The root part is the one that ships.
    cargo build --release --locked --features test-hooks --bin rekindle \
        --manifest-path "$APP/Cargo.toml" --target-dir "$APP/build/vm-client"
    if [[ ${SCENARIO:-} == real ]]; then
        # What the computer has before: Rekindle as 2.0.2 had it.
        mkdir -p "$D/old-src" "$D/fs"
        git -C "$APP/../.." archive --format=tar v2.0.2 -- apps/rekindle profile/airootfs/etc/default/grub \
            profile/airootfs/usr/share/plymouth/themes/forge-os | tar -x -C "$D/old-src"
        o="$D/old-src/apps/rekindle"
        cargo build --release --locked --manifest-path "$o/Cargo.toml" --target-dir "$APP/build/old-cargo"
        cargo build --release --locked --features test-hooks --bin rekindle \
            --manifest-path "$o/Cargo.toml" --target-dir "$APP/build/old-client"
        mkdir -p "$o/build"
        ln -s "$APP/build/old-cargo" "$o/build/cargo"
        [[ -x ${HEARTH_COMP:-} ]] || { echo "HEARTH_COMP: a built hearth-comp" >&2; exit 1; }
        cp "$HEARTH_COMP" "$D/hearth-comp"
        strip "$D/hearth-comp"
        cp -R "$APP/../../packages/forge-start/." "$D/fs/"
        (cd "$D/fs" && PKGDEST="$D/fs" BUILDDIR="$D/fs/b" makepkg --nodeps --force >"$D/makepkg.log" 2>&1) ||
            { tail -20 "$D/makepkg.log"; exit 1; }
    fi
    exec unshare -r -m bash "$0" "$D" "$PORT" inside
fi
export TMPDIR=/tmp
tool="$APP/build/cargo/debug/rekindle-release"
mkdir -p "$D"/{root,feed/releases/download/feed,pkg/old,pkg/new,esp,db}

# Downloads only; unpacking is pacman's below.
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
more=()
[[ ${SCENARIO:-} != dkms ]] || more=(dkms)
[[ ${SCENARIO:-} != screen ]] || more=(dkms plymouth ttf-dejavu)
# What the login screens and Hearth need: there before, as on a 2.0.2 computer,
# all but greetd, which the update has to fetch.
[[ ${SCENARIO:-} != real ]] || more=(plymouth ttf-dejavu sddm xorg-server mesa libglvnd seatd libinput
    libxkbcommon libdisplay-info libdrm wayland pam polkit)
greetd=()
[[ ${SCENARIO:-} != real ]] || greetd=(greetd greetd-agreety)
fetch -Sw base linux linux-lts mkinitcpio btrfs-progs grub polkit libnotify fakeroot dosfstools "${more[@]}" "${greetd[@]}" >/dev/null
locate() { # package name
    local f
    f=$(fetch -Sp --print-format '%f' "$1" | tail -1)
    [[ -f $D/cache/$f ]] && echo "$D/cache/$f" || echo "/var/cache/pacman/pkg/$f"
}

# A package repackaged under the name "linux".
as_linux() { # source-package version into [extra-config]
    local w
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    bsdtar -xf "$1" -C "$w"
    rm -f "${w:?}/.MTREE" "${w:?}/.BUILDINFO" "${w:?}/.INSTALL"
    local base
    for base in "$w"/usr/lib/modules/*/pkgbase; do echo linux >"$base"; done
    sed -i "s/^pkgname = .*/pkgname = linux/; s/^pkgbase = .*/pkgbase = linux/; s/^pkgver = .*/pkgver = $2/; /^provides = /d; /^conflict = /d; /^replaces = /d" "$w/.PKGINFO"
    if [[ -n ${4:-} ]]; then
        mkdir -p "$w/etc/mkinitcpio.conf.d" "$w/etc/initcpio/install" "$w/etc/initcpio/hooks"
        echo "$4" >"$w/etc/mkinitcpio.conf.d/zz-test.conf"
        # A start-up image that hangs for ever.
        printf 'build() { add_runscript; }\n' >"$w/etc/initcpio/install/hang"
        printf 'run_hook() { echo "this system does not start"; while :; do sleep 9; done; }\n' >"$w/etc/initcpio/hooks/hang"
    fi
    local top=()
    for base in "$w"/*; do top+=("${base##*/}"); done
    bsdtar --zstd -cf "$3/linux-$2-x86_64.pkg.tar.zst" -C "$w" .PKGINFO "${top[@]}"
}
as_linux "$(locate linux-lts)" 6.18-1 "$D/pkg/old"
app() { # name version into
    local w
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    mkdir -p "$w/usr/bin"
    echo "$1 $2" >"$w/usr/bin/forge-$1"
    printf 'pkgname = %s\npkgbase = %s\npkgver = %s\npkgdesc = test\nbuilddate = 1\nsize = 10\narch = any\n' "$1" "$1" "$2" >"$w/.PKGINFO"
    bsdtar --zstd -cf "$3/$1-$2-any.pkg.tar.zst" -C "$w" .PKGINFO usr
}
if [[ ${SCENARIO:-} != real ]]; then
    app hearth 1.0-1 "$D/pkg/old"
    app hearth 1.0-2 "$D/pkg/new"
else
    # A Hearth that draws: the test login screen's stand-in session, and for
    # the new version a hearth-comp that can be the login screen.
    hearth() { # version into hearth-comp?
        local w s="$APP/../.."
        w=$(mktemp -d "$D/pkg/work.XXXXXX")
        install -Dm755 "$s/packages/forge-login/vm/session.sh" "$w/usr/bin/hearth-session"
        install -Dm644 "$s/de/session/hearth.desktop" "$w/usr/share/wayland-sessions/hearth.desktop"
        install -d "$w/usr/share/wallpapers" "$w/usr/share/fonts/plus-jakarta-sans"
        cp -r "$s/de/session/wallpapers/ForgeStillWater" "$w/usr/share/wallpapers/"
        cp /usr/share/fonts/plus-jakarta-sans/PlusJakartaSans-Variable.ttf "$w/usr/share/fonts/plus-jakarta-sans/"
        [[ -z ${3:-} ]] || install -m755 "$D/hearth-comp" "$w/usr/bin/hearth-comp"
        printf 'pkgname = hearth\npkgbase = hearth\npkgver = %s\npkgdesc = test\nbuilddate = 1\nsize = 10\narch = any\n' "$1" >"$w/.PKGINFO"
        bsdtar --zstd -cf "$2/hearth-$1-any.pkg.tar.zst" -C "$w" .PKGINFO usr
    }
    hearth 1.0-1 "$D/pkg/old"
    hearth 1.0-2 "$D/pkg/new" yes
fi
if [[ ${SCENARIO:-} == soname ]]; then
    lib() { # version soname-number into
        local w
        w=$(mktemp -d "$D/pkg/work.XXXXXX")
        mkdir -p "$w/usr/lib"
        echo "$1" >"$w/usr/lib/libforgetest.so.$2"
        printf 'pkgname = libforgetest\npkgbase = libforgetest\npkgver = %s\npkgdesc = test\nbuilddate = 1\nsize = 10\narch = any\n' "$1" >"$w/.PKGINFO"
        bsdtar --zstd -cf "$3/libforgetest-$1-any.pkg.tar.zst" -C "$w" .PKGINFO usr
    }
    lib 1-1 0 "$D/pkg/old"
    # An application whose program loads the library's first number.
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    mkdir -p "$w/usr/bin"
    : >"$w/empty.c"
    cc -shared -nostdlib -Wl,-soname,libforgetest.so.0 -o "$w/so" "$w/empty.c"
    cc -shared -nostdlib -Wl,--no-as-needed -o "$w/usr/bin/forge-etch" "$w/empty.c" "$w/so"
    printf 'pkgname = etch\npkgbase = etch\npkgver = 1.0-1\npkgdesc = test\nbuilddate = 1\nsize = 10\narch = any\n' >"$w/.PKGINFO"
    bsdtar --zstd -cf "$D/pkg/old/etch-1.0-1-any.pkg.tar.zst" -C "$w" .PKGINFO usr
fi

# Two more kernels beside "linux", which alone is started: copies of it under
# releases of their own. Each with headers, stand-ins too: the stand-in driver
# compiles nothing.
release_in() { bsdtar -tf "$1" | sed -n 's,^usr/lib/modules/\([^/]*\)/pkgbase$,\1,p'; }
headers() { # kernel-name release version into
    local w
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    mkdir -p "$w/usr/lib/modules/$2/build/include"
    : >"$w/usr/lib/modules/$2/build/include/stand-in"
    printf 'pkgname = %s-headers\npkgbase = %s\npkgver = %s\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\n' "$1" "$1" "$3" >"$w/.PKGINFO"
    bsdtar --zstd -cf "$4/$1-headers-$3-any.pkg.tar.zst" -C "$w" .PKGINFO usr
}
more_kernels() { # the-linux-package version into
    local release name w
    release=$(release_in "$1")
    headers linux "$release" "$2" "$3"
    for name in linux-two linux-three; do
        w=$(mktemp -d "$D/pkg/work.XXXXXX")
        bsdtar -xf "$1" -C "$w" .PKGINFO usr/lib/modules
        mv "$w/usr/lib/modules/$release" "$w/usr/lib/modules/$release-${name#linux-}"
        echo "$name" >"$w/usr/lib/modules/$release-${name#linux-}/pkgbase"
        sed -i "s/^pkgname = .*/pkgname = $name/; s/^pkgbase = .*/pkgbase = $name/" "$w/.PKGINFO"
        bsdtar --zstd -cf "$3/$name-$2-x86_64.pkg.tar.zst" -C "$w" .PKGINFO usr
        headers "$name" "$release-${name#linux-}" "$2" "$3"
    done
}
# The real two kernels, as packaged; Zen is a copy of LTS. CUDA and Ollama are
# stand-ins with the real names and dependencies.
if [[ ${SCENARIO:-} == cleanup ]]; then
    rm "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst"
    cp "$(locate linux)" "$(locate linux-lts)" "$D/pkg/old/"
    lts=$(release_in "$(locate linux-lts)")
    z=$(mktemp -d "$D/pkg/work.XXXXXX")
    bsdtar -xf "$(locate linux-lts)" -C "$z" .PKGINFO usr/lib/modules
    mv "$z/usr/lib/modules/$lts" "$z/usr/lib/modules/$lts-zen"
    echo linux-zen >"$z/usr/lib/modules/$lts-zen/pkgbase"
    sed -i "s/^pkgname = .*/pkgname = linux-zen/; s/^pkgbase = .*/pkgbase = linux-zen/; /^provides = /d" "$z/.PKGINFO"
    bsdtar --zstd -cf "$D/pkg/old/linux-zen-1-1-x86_64.pkg.tar.zst" -C "$z" .PKGINFO usr
    stand() { # name into depends...
        local w n=$1 to=$2
        shift 2
        w=$(mktemp -d "$D/pkg/work.XXXXXX")
        mkdir -p "$w/usr/share/$n"
        echo "$n" >"$w/usr/share/$n/x"
        {
            printf 'pkgname = %s\npkgbase = %s\npkgver = 1-1\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\n' "$n" "$n"
            for d in "$@"; do echo "depend = $d"; done
        } >"$w/.PKGINFO"
        bsdtar --zstd -cf "$to/$n-1-1-any.pkg.tar.zst" -C "$w" .PKGINFO usr
    }
    o="$D/pkg/old"
    stand linux-zen-headers "$o"
    stand ollama "$o"
    stand opencl-nvidia "$o"
    stand cccl "$o"
    stand cuda "$o" cccl opencl-nvidia
    stand ollama-cuda "$o" ollama cuda
fi

if [[ ${SCENARIO:-} == dkms ]]; then
    more_kernels "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst" 6.18-1 "$D/pkg/old"
    # "standin" compiles for the running kernel alone, "pad" for all. A real
    # module stands for what they build.
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    one=$(bsdtar -tf "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst" | grep -m1 '\.ko\.zst$')
    for m in standin pad; do
        mkdir -p "$w/usr/src/$m-1.0"
        bsdtar -xOf "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst" "$one" | zstd -dc >"$w/usr/src/$m-1.0/real"
        printf 'PACKAGE_NAME=%s\nPACKAGE_VERSION=1.0\nBUILT_MODULE_NAME[0]=%s\nDEST_MODULE_LOCATION[0]=/kernel/extra\nSTRIP[0]=no\nAUTOINSTALL=yes\nMAKE[0]="sh make.sh ${kernelver}"\nCLEAN=true\n' "$m" "$m" >"$w/usr/src/$m-1.0/dkms.conf"
        echo "cp real $m.ko" >"$w/usr/src/$m-1.0/make.sh"
    done
    sed -i '1i case $1 in *-two | *-three) echo "standin does not compile here"; exit 1 ;; esac' "$w/usr/src/standin-1.0/make.sh"
    printf 'pkgname = standin-dkms\npkgbase = standin-dkms\npkgver = 1.0-1\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\n' >"$w/.PKGINFO"
    bsdtar --zstd -cf "$D/pkg/old/standin-dkms-1.0-1-any.pkg.tar.zst" -C "$w" .PKGINFO usr
fi

# A graphics driver as dkms builds it, with make taking its time.
if [[ ${SCENARIO:-} == screen ]]; then
    headers linux "$(release_in "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst")" 6.18-1 "$D/pkg/old"
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    one=$(bsdtar -tf "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst" | grep -m1 '\.ko\.zst$')
    s="$w/usr/src/standin-1.0"
    mkdir -p "$s"
    bsdtar -xOf "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst" "$one" | zstd -dc >"$s/real"
    printf 'PACKAGE_NAME=standin\nPACKAGE_VERSION=1.0\nBUILT_MODULE_NAME[0]=standin\nDEST_MODULE_LOCATION[0]=/kernel/extra\nSTRIP[0]=no\nAUTOINSTALL=yes\nMAKE[0]="sh make.sh"\nCLEAN=true\n' >"$s/dkms.conf"
    printf 'i=0\nwhile [ $i -lt 300 ]; do i=$((i + 1)); echo "  CC [M]  file$i.o"; sleep 0.1; done\ncp real standin.ko\n' >"$s/make.sh"
    printf 'pkgname = standin-dkms\npkgbase = standin-dkms\npkgver = 1.0-1\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\n' >"$w/.PKGINFO"
    bsdtar --zstd -cf "$D/pkg/old/standin-dkms-1.0-1-any.pkg.tar.zst" -C "$w" .PKGINFO usr
fi

# The root.
R="$D/root"
mkdir -p "$R"/{var/lib/pacman,var/log,etc/mkinitcpio.conf.d,boot,dev,proc,sys,run,tmp}
# No autodetect: the images must suit the test machine, not this one.
cat >"$R/etc/mkinitcpio.conf.d/test.conf" <<'CONF'
MODULES=(virtio_blk virtio_pci btrfs vfat)
HOOKS=(base udev modconf block btrfs filesystems)
CONF
[[ ! ${SCENARIO:-} =~ ^(screen|real)$ ]] ||
    printf 'MODULES+=(bochs)\nHOOKS=(base udev plymouth modconf block btrfs filesystems)\n' >>"$R/etc/mkinitcpio.conf.d/test.conf"
# Rekindle as a package, built as its PKGBUILD lays it out, with the test's key
# and feed in it.
rekindle_package() { # source-folder client version into depends...
    local src=$1 client=$2 v=$3 into=$4 w
    shift 4
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    (
        pkgdir="$w" startdir="$src"
        FORGE_VERSION=${v%-*}
        set +u
        # shellcheck source=/dev/null
        source "$src/PKGBUILD"
        package
    )
    install -m755 "$client" "$w/usr/bin/rekindle"
    rm -f "$w"/usr/share/rekindle/keys/*
    install -m644 "$D/public.pub" "$w/usr/share/rekindle/keys/forge.pub"
    echo "http://10.0.2.2:$PORT/releases/download" >"$w/usr/share/rekindle/feed"
    {
        printf 'pkgname = rekindle\npkgbase = rekindle\npkgver = %s\npkgdesc = test\nbuilddate = 1\nsize = 10\narch = x86_64\n' "$v"
        for d in "$@"; do echo "depend = $d"; done
    } >"$w/.PKGINFO"
    bsdtar --zstd -cf "$into/rekindle-$v-x86_64.pkg.tar.zst" -C "$w" .PKGINFO usr
}
# The real forge-login, as its PKGBUILD lays it out.
login_package() { # into
    local src="$APP/../../packages/forge-login" w
    w=$(mktemp -d "$D/pkg/work.XXXXXX")
    (
        pkgdir="$w" startdir="$src"
        set +u
        # shellcheck source=/dev/null
        source "$src/PKGBUILD"
        package
        {
            printf 'pkgname = %s\npkgbase = %s\npkgver = %s-%s\npkgdesc = test\nbuilddate = 1\nsize = 10\narch = any\n' "$pkgname" "$pkgname" "$pkgver" "$pkgrel"
            for d in "${depends[@]}"; do echo "depend = $d"; done
        } >"$w/.PKGINFO"
        cp "$src/$install" "$w/.INSTALL"
        # Not in the package yet: this test is of the day it is.
        install -Dm644 /dev/null "$w/usr/share/forge-login/for-everyone"
    )
    bsdtar --zstd -cf "$1/forge-login-0.1.0-1-any.pkg.tar.zst" -C "$w" .PKGINFO .INSTALL etc usr
}
if [[ ${SCENARIO:-} == real ]]; then
    REKINDLE_KEY_PASSWORD= "$tool" keygen "$D/secret.key" "$D/public.pub" >/dev/null
    rm "$D/pkg/old/linux-6.18-1-x86_64.pkg.tar.zst"
    as_linux "$(locate linux)" 7.0-1 "$D/pkg/old"
    cp "$(locate linux-lts)" "$D/pkg/old/"
    rekindle_package "$D/old-src/apps/rekindle" "$APP/build/old-client/release/rekindle" 2.0.2-1 "$D/pkg/old"
    rekindle_package "$APP" "$APP/build/vm-client/release/rekindle" 2.1-1 "$D/pkg/new" forge-start forge-login
    login_package "$D/pkg/new"
    cp "$D"/fs/forge-start-*.pkg.tar.zst "$D/pkg/new/"
fi
others=()
# (greetd is left for the update to bring.)
for f in $(fetch -Sp --print-format '%f' base mkinitcpio btrfs-progs grub polkit libnotify fakeroot dosfstools "${more[@]}"); do
    [[ -f $D/cache/$f ]] && others+=("$D/cache/$f") || others+=("/var/cache/pacman/pkg/$f")
done
# These end with the mount namespace, when this script does.
mount --rbind /dev "$R/dev"
mount --rbind /proc "$R/proc"
mount --rbind /sys "$R/sys"
mount -t tmpfs tmpfs "$R/tmp"
printf '[options]\nArchitecture = auto\nSigLevel = Never\nLocalFileSigLevel = Never\n\n[core]\nServer = file:///var/log/vmtest/arch\n' >"$D/guest-pacman.conf"
pacman --root "$R" --dbpath "$R/var/lib/pacman" --config "$D/guest-pacman.conf" --cachedir "$D/cache" \
    --logfile "$R/var/log/pacman.log" --disable-sandbox --noconfirm -U "${others[@]}" "$D"/pkg/old/*.pkg.tar.zst \
    >"$D/pacstrap.log" 2>&1 || { tail -30 "$D/pacstrap.log"; exit 1; }
umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"
test -s "$R/boot/initramfs-linux.img"
install -m644 "$D/guest-pacman.conf" "$R/etc/pacman.conf"

# The key and a feed with one release.
[[ -e $D/secret.key ]] || REKINDLE_KEY_PASSWORD= "$tool" keygen "$D/secret.key" "$D/public.pub" >/dev/null
if [[ ${SCENARIO:-} == repo ]]; then
    app hearth 1.0-3 "$D/pkg"
fi
release() { # version previous packages...
    local v=$1 dir="$D/feed/releases/download/v$1" prev=$2
    shift 2
    mkdir -p "$dir"
    cp "$@" "$dir/"
    [[ $prev == - ]] || cp "${prev%/*}/forge-os.db" "$dir/forge-os.db.tar.gz"
    repo-add --quiet "$dir/forge-os.db.tar.gz" "$dir"/*.pkg.tar.zst >/dev/null
    cp --remove-destination "$dir/forge-os.db.tar.gz" "$dir/forge-os.db"
    rm -f "${dir:?}"/forge-os.db.tar.gz* "${dir:?}"/forge-os.files*
    for f in "$dir"/*.pkg.tar.zst; do bsdtar -xOf "$f" .PKGINFO | sed -n "s/^pkgname = \(.*\)/\1 hash-$v/p"; done >"$D/built"
    : >"$D/keep"
    [[ ${SCENARIO:-} != soname || $prev == - ]] || echo "etch hash-2.0.1" >"$D/keep"
    echo "Test: An update for the test machine." >"$D/notes"
    "$tool" manifest "$dir" "version=$v" min-from=2.0 "tag=v$v" "notes=$D/notes" optional= live= \
        "previous=$prev" "built=$D/built" "keep=$D/keep"
    REKINDLE_KEY_PASSWORD= "$tool" sign "$D/secret.key" "$dir/release.json"
}
if [[ ${SCENARIO:-} == soname ]]; then
    release 2.0.1 - "$D"/pkg/old/{etch,hearth}-*.pkg.tar.zst
    release 2.1 "$D/feed/releases/download/v2.0.1/release.json" "$D"/pkg/new/hearth-1.0-2-any.pkg.tar.zst
elif [[ ${SCENARIO:-} == real ]]; then
    release 2.1 - "$D"/pkg/new/*.pkg.tar.zst
else
    release 2.1 - "$D"/pkg/new/hearth-1.0-2-any.pkg.tar.zst
fi
pointed=2.1
if [[ ${SCENARIO:-} == repo ]]; then
    release 2.2 "$D/feed/releases/download/v2.1/release.json" "$D"/pkg/hearth-1.0-3-any.pkg.tar.zst
    pointed=2.2
fi
"$tool" channel "$D/feed/releases/download/feed" stable 100 30 "v$pointed" "$D/feed/releases/download/v$pointed/release.json" /dev/null ""
REKINDLE_KEY_PASSWORD= "$tool" sign "$D/secret.key" "$D/feed/releases/download/feed/channel-stable.json"

# Arch, twice: with a kernel that will not start (its start-up image
# never finishes) and with a good one.
for kind in broken good; do
    a="$R/var/log/vmtest/arch-$kind"
    mkdir -p "$a"
    if [[ $kind == broken ]]; then
        as_linux "$(locate linux)" 7.0-1 "$a" 'HOOKS=(base hang)'
    else
        as_linux "$(locate linux)" 7.0-2 "$a" '# as good as ever'
    fi
    [[ ${SCENARIO:-} != soname ]] || lib 2-1 1 "$a"
    for p in "${greetd[@]}"; do cp "$(locate "$p")" "$a/"; done
    if [[ ${SCENARIO:-} == cleanup ]]; then
        rm "$a"/linux-*.pkg.tar.zst
        cp "$(locate linux)" "$a/"
        stand ollama-vulkan "$a" ollama
    fi
    [[ ${SCENARIO:-} != dkms || $kind != good ]] || more_kernels "$a/linux-7.0-2-x86_64.pkg.tar.zst" 7.0-2 "$a"
    [[ ${SCENARIO:-} != screen ]] || headers linux "$(release_in "$(locate linux)")" 7.0-2 "$a"
    repo-add --quiet "$a/core.db.tar.gz" "$a"/*.pkg.tar.zst >/dev/null
done
echo "${SCENARIO:-}" >"$R/var/log/vmtest/scenario"
# Forge's theme as it was shipped before, which the update is to replace.
if [[ ${SCENARIO:-} == screen ]]; then
    theme="$R/usr/share/plymouth/themes/forge-os"
    mkdir -p "$theme"
    cp "$APP/../../profile/airootfs/usr/share/plymouth/themes/forge-os"/* "$theme/"
    cp "$APP/tests/common/forge-os.script.2026-10" "$theme/forge-os.script"
    printf '[Daemon]\nTheme=forge-os\nShowDelay=0\n' >"$R/etc/plymouth/plymouthd.conf"
    mkdir -p "$D/shots"
fi

if [[ ${SCENARIO:-} =~ ^(repo|real)$ ]]; then
    v="$R/var/log/vmtest"
    g=$(mktemp -d /tmp/fk-vm.XXXXXX)
    gpg --homedir "$g" --batch --quiet --passphrase '' --quick-generate-key "Test <test@forge-os.invalid>" ed25519 sign never
    print=$(gpg --homedir "$g" --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" { print $10; exit }')
    # forge-keyring, as its PKGBUILD makes it, with a key of the test's own.
    k="$D/pkg/keyring"
    cp -r "$APP/../../packages/forge-keyring" "$k"
    gpg --homedir "$g" --batch --export "$print" >"$k/forge.gpg"
    echo "$print:4:" >"$k/forge-trusted"
    (
        pkgdir="$k/tree" startdir="$k"
        # shellcheck source=/dev/null
        source "$k/PKGBUILD"
        package
    )
    printf 'pkgname = forge-keyring\npkgbase = forge-keyring\npkgver = 1.0.0-1\npkgdesc = test\nbuilddate = 1\nsize = 1\narch = any\nbackup = etc/pacman.d/forge-mirrorlist\n' >"$k/tree/.PKGINFO"
    cp "$k/forge-keyring.install" "$k/tree/.INSTALL"
    bsdtar --zstd -cf "$v/forge-keyring.pkg.tar.zst" -C "$k/tree" .PKGINFO .INSTALL etc usr
    # What "latest" holds after each release, signed; and one without the
    # database's signature.
    versions=(2.1 2.2 unsigned)
    [[ $SCENARIO != real ]] || versions=(2.1)
    for version in "${versions[@]}"; do
        to="$D/feed/releases/download/latest-$version"
        from="$D/feed/releases/download/v${version/unsigned/2.2}"
        mkdir -p "$to"
        cp "$from"/*.pkg.tar.zst "$from/forge-os.db" "$to/"
        for f in "$to"/*; do gpg --homedir "$g" --batch --detach-sign "$f"; done
    done
    rm -f "$D/feed/releases/download/latest-unsigned/forge-os.db.sig"
    echo "$PORT" >"$v/port"
    mkdir -p "$v/arch-none"
    bsdtar -czf "$v/arch-none/core.db" -T /dev/null
    gpgconf --homedir "$g" --kill all
    rm -rf "${g:?}"
fi

# Rekindle, as its PKGBUILD lays it out. The 2.0.2 computer has its package.
if [[ ${SCENARIO:-} != real ]]; then
(
    pkgdir="$R" startdir="$APP"
    FORGE_VERSION=2.0
    set +u
    # shellcheck source=/dev/null
    source "$APP/PKGBUILD"
    package
)
install -m755 "$APP/build/vm-client/release/rekindle" "$R/usr/bin/rekindle"
install -m644 "$D/public.pub" "$R/usr/share/rekindle/keys/forge.pub"
echo "http://10.0.2.2:$PORT/releases/download" >"$R/usr/share/rekindle/feed"
else
    # As 2.0.2 left a computer: its splash and its GRUB settings.
    was="$D/old-src/profile/airootfs"
    mkdir -p "$R/usr/share/plymouth/themes/forge-os" "$R/var/vm" "$D/shots"
    cp "$was"/usr/share/plymouth/themes/forge-os/* "$R/usr/share/plymouth/themes/forge-os/"
    printf '[Daemon]\nTheme=forge-os\nShowDelay=0\n' >"$R/etc/plymouth/plymouthd.conf"
    sed -e 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=2/' -e 's/nvidia-drm.modeset=1//' \
        -e 's|^GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX="console=ttyS0 systemd.mask=serial-getty@ttyS0.service plymouth.ignore-serial-consoles"|' \
        "$was/etc/default/grub" >"$R/var/vm/default-grub"
    # The newest kernel first, the LTS as the spare.
    echo 'GRUB_TOP_LEVEL="/boot/vmlinuz-linux"' >>"$R/var/vm/default-grub"
    install -Dm644 "$APP/vm/cut-point" "$R/usr/local/lib/vm-cut"
    install -Dm755 "$APP/vm/cut-images" "$R/etc/initcpio/post/zz-vmcut"
    install -Dm755 "$APP/vm/cut-menu" "$R/etc/grub.d/99_zz-vmcut"
    ln -s /usr/lib/systemd/system/sddm.service "$R/etc/systemd/system/display-manager.service"
    # The images must hold that splash.
    mount --rbind /dev "$R/dev"; mount --rbind /proc "$R/proc"; mount --rbind /sys "$R/sys"; mount -t tmpfs tmpfs "$R/tmp"
    chroot "$R" mkinitcpio -P >"$D/mkinitcpio.log" 2>&1 || { tail -30 "$D/mkinitcpio.log"; exit 1; }
    umount -l "$R/dev" "$R/proc" "$R/sys" "$R/tmp"
fi
install -Dm755 "$APP/vm/guest.sh" "$R/usr/local/bin/vmtest"
mkdir -p "$R"/etc/systemd/system/{graphical,multi-user}.target.wants "$R/etc/systemd/network"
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
cat >"$R/etc/systemd/system/vmtest-early.service" <<'UNIT'
[Unit]
After=local-fs.target systemd-modules-load.service
Before=rekindle-watch.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/vmtest early

[Install]
WantedBy=multi-user.target
UNIT
ln -s ../vmtest-early.service "$R/etc/systemd/system/multi-user.target.wants/"
ln -s ../vmtest.service "$R/etc/systemd/system/graphical.target.wants/"
ln -sf /usr/lib/systemd/system/graphical.target "$R/etc/systemd/system/default.target"
ln -sf /usr/lib/systemd/system/systemd-networkd.service "$R/etc/systemd/system/multi-user.target.wants/"
printf '[Match]\nName=en*\n[Network]\nDHCP=yes\n' >"$R/etc/systemd/network/20-wired.network"
echo vmtest >"$R/etc/hostname"
: >"$R/etc/machine-id"

# The disks.
ROOT_UUID=11111111-2222-3333-4444-555555555555
ESP_UUID=B007-0001
cat >"$R/etc/fstab" <<FSTAB
UUID=$ROOT_UUID / btrfs rw,subvol=@ 0 0
UUID=$ROOT_UUID /home btrfs rw,subvol=@home 0 0
UUID=$ROOT_UUID /var/log btrfs rw,subvol=@log 0 0
UUID=$ROOT_UUID /var/cache btrfs rw,subvol=@cache 0 0
UUID=$ESP_UUID /boot vfat rw 0 2
FSTAB
pool="$D/pool"
mkdir -p "$pool"/{@home,@snapshots}
# /boot goes to its own partition.
mv "$R/boot" "$D/boot"
mkdir "$R/boot"
mv "$R/var/log" "$pool/@log"
mv "$R/var/cache" "$pool/@cache"
mkdir "$R/var/log" "$R/var/cache"
mv "$R" "$pool/@"
truncate -s 8G "$D/disk.img"
mkfs.btrfs -q -U $ROOT_UUID -r "$pool" --subvol @ --subvol @home --subvol @log --subvol @cache --subvol @snapshots "$D/disk.img"

mkdir -p "$D/esp/EFI/BOOT" "$D/esp/grub"
# As grub-install leaves them.
cp -r /usr/lib/grub/x86_64-efi "$D/esp/grub/"
cp "$D"/boot/vmlinuz-* "$D"/boot/initramfs-* "$D/esp/"
splash=""
[[ ${SCENARIO:-} != screen ]] || splash=" quiet splash plymouth.ignore-serial-consoles"
cat >"$D/esp/grub/grub.cfg" <<CFG
set default=0
set timeout=1
serial --unit=0 --speed=115200
terminal_input serial
terminal_output serial
menuentry "Forge" {
    search --no-floppy --fs-uuid --set=root $ESP_UUID
    linux /vmlinuz-linux root=UUID=$ROOT_UUID rw rootflags=subvol=@ console=ttyS0 loglevel=4 systemd.mask=serial-getty@ttyS0.service$splash
    initrd /initramfs-linux.img
}
if [ -f \$prefix/custom.cfg ]; then source \$prefix/custom.cfg; fi
CFG
printf 'search --no-floppy --fs-uuid --set=root %s\nset prefix=($root)/grub\nconfigfile $prefix/grub.cfg\n' $ESP_UUID >"$D/embedded.cfg"
grub-mkstandalone -O x86_64-efi -o "$D/esp/EFI/BOOT/BOOTX64.EFI" "boot/grub/grub.cfg=$D/embedded.cfg"
truncate -s 600M "$D/esp.img"
mkfs.fat -F32 -i B0070001 "$D/esp.img" >/dev/null
MTOOLS_SKIP_CHECK=1 mcopy -s -i "$D/esp.img" "$D"/esp/* ::
echo "built: $D"
