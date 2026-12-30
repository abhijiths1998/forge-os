#!/usr/bin/env bash
# What .github/workflows/release.yml runs, as root inside its Arch container:
# build the packages that changed, as utils/release.sh decides it, test them,
# and leave them with build.json in /work/dist. It holds no key and no token.
#
#   ci-build.sh VERSION CHANNEL OWNER/REPOSITORY      /src: the checkout
set -euo pipefail
shopt -s nullglob

version=$1 channel=$2 repo=$3
[[ $version =~ ^[0-9]+(\.[0-9]+)*$ && $channel =~ ^(stable|early)$ ]] || { echo "bad version or channel" >&2; exit 1; }

# Flutter is exactly this one: 3.50.3 and later leave the desktop's panels empty.
FLUTTER_URL=https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.50.1-stable.tar.xz
FLUTTER_SHA256=4ad17fc8462fbcef2ba19ff4a78c0a16b7147fde1add8578e267ea62cdb92678

# github-cli: the publishing tests run release.sh, which wants it there.
pacman -Syu --noconfirm --needed git jq curl rust bubblewrap unzip which github-cli nftables iproute2 iputils python
useradd -m builder
cp -a /src /work/repo
mkdir -p /work/dist /work/previous
chown -R builder: /work
root=/work/repo
as_builder() { runuser -u builder -- env HOME=/home/builder PATH="/opt/flutter/bin:$PATH" "$@"; }

# Bloomery is built against pamac, which is not in Arch's repositories; users'
# computers have it from Chaotic-AUR. That repository is not added here (the
# AUR has carried malware this year): this one file is taken, pinned by its
# checksum, which was checked against Chaotic's signature when it was pinned
# (key 67BF8CA6DA181643C9723B4ED6C9442437365605). Only its header, its .pc and
# its libraries are unpacked, and nothing of it is run.
PAMAC=pamac-11.7.5-1-x86_64.pkg.tar.zst
PAMAC_SHA256=4867016bdbc42a2bd658134440acb526cea9e90a33a3c99306b3c8305c8c0cdb
curl -fsSL --retry 3 -o "/tmp/$PAMAC" "https://geo-mirror.chaotic.cx/chaotic-aur/x86_64/$PAMAC" || {
    echo "$PAMAC is gone from the Chaotic-AUR mirror: pin the newer file in utils/publish/ci-build.sh (name and sha256, after checking its .sig)" >&2
    exit 1
}
echo "$PAMAC_SHA256  /tmp/$PAMAC" | sha256sum --strict -c -
bsdtar -xf "/tmp/$PAMAC" -C / --no-same-owner usr/include/pamac.h 'usr/lib/libpamac*' usr/lib/pkgconfig/pamac.pc
rm "/tmp/$PAMAC"

# Every package's dependencies from Arch. Forge's own are built here, and
# Flutter is the pinned one. What pamac's library itself needs comes first.
own=" pamac " wanted=(pacman glib2 libsoup3 json-glib appstream)
for f in "$root"/{apps,packages}/*/PKGBUILD; do d=${f%/PKGBUILD}; own+=" ${d##*/} "; done
for f in "$root"/{apps,packages}/*/PKGBUILD; do
    d=${f%/PKGBUILD}
    [[ ${d##*/} != foundry && ${d##*/} != crucible ]] || continue
    info=$(cd "$d" && as_builder makepkg --printsrcinfo)
    while read -r dep; do
        dep=${dep%%[<>=:]*}
        [[ $own == *" $dep "* || $dep == flutter* ]] || wanted+=("$dep")
    done < <(sed -n 's/^\t\(make\|check\)\{0,1\}depends = //p' <<<"$info")
done
found=()
for dep in $(printf '%s\n' "${wanted[@]}" | sort -u); do
    if pacman -T "$dep" >/dev/null; then continue; fi
    if pacman -Sp "$dep" >/dev/null 2>&1; then found+=("$dep"); else echo "note: $dep is not in Arch's repositories"; fi
done
pacman -S --noconfirm --needed --asdeps "${found[@]}"

curl -fsSL --retry 3 -o /tmp/flutter.tar.xz "$FLUTTER_URL"
echo "$FLUTTER_SHA256  /tmp/flutter.tar.xz" | sha256sum --strict -c -
tar -xJf /tmp/flutter.tar.xz -C /opt
rm /tmp/flutter.tar.xz
chown -R builder: /opt/flutter
as_builder flutter config --no-analytics --enable-linux-desktop
as_builder flutter precache --linux

# The release computers are on now: public files, checked by their signatures.
base=https://github.com/$repo/releases/download
previous=()
code=$(curl -sSL --retry 3 -o "/work/previous/channel-$channel.json" -w '%{http_code}' "$base/feed/channel-$channel.json")
case $code in
    404) echo "nothing is published to $channel yet" ;;
    200)
        tag=$(jq -r .tag "/work/previous/channel-$channel.json")
        [[ $tag =~ ^[A-Za-z0-9._-]+$ ]] || { echo "the published list names no release" >&2; exit 1; }
        get() { curl -fsSL --retry 3 -o "/work/previous/${2}" "$base/$1/$2"; }
        get feed "channel-$channel.json.minisig"
        for f in release.json release.json.minisig forge-os.db; do get "$tag" "$f"; done
        previous=(--previous /work/previous)
        ;;
    *) echo "GitHub answered $code for the published list" >&2; exit 1 ;;
esac
chown -R builder: /work/previous

if ! as_builder env FORGE_GITHUB_REPO="$repo" FORGE_RELEASE_OUT=/work/out \
    "$root/utils/release.sh" "$version" --build-only /work/dist --channel "$channel" "${previous[@]}"; then
    # A package that was built has a .head file; the others' logs say why not.
    for log in /work/out/build/*.log; do
        name=${log##*/}
        [[ -f /work/out/build/pkgs/${name%.log}.head ]] || { echo "==> last lines of $name"; tail -n 60 "$log"; }
    done
    exit 1
fi

# Tests of what is in this release. makepkg ran each PKGBUILD's own check().
built=$(jq -r '.built | keys[]' /work/dist/build.json)
# shellcheck disable=SC2016 # $1 is for the inner shell
flutter_test() {
    echo "==> flutter test in ${1#"$root/"}"
    as_builder bash -c 'cd "$1" && flutter pub get && flutter test' _ "$1" || failed+=("flutter test in ${1#"$root/"}")
}
cargo_test() {
    echo "==> cargo test $*"
    as_builder cargo test --locked --no-fail-fast "$@" || failed+=("cargo test $*")
}
# All of them run, so that one try tells everything that is wrong.
failed=()
# What a login gives a person, and the desktop's tests put their sockets in.
runtime=/run/user/$(id -u builder)
install -d -m700 -o builder -g builder "$runtime"
export XDG_RUNTIME_DIR=$runtime
flutter_test "$root/apps/forge_ui"
for name in $built; do
    d=$root/apps/$name
    [[ ! -f $d/core/Cargo.toml ]] || cargo_test --manifest-path "$d/core/Cargo.toml"
    [[ ! -f $d/pubspec.yaml || ! -d $d/test ]] || flutter_test "$d"
    if [[ $name == hearth ]]; then
        # touchstone's test starts the real daemon, which the tests do not build.
        as_builder cargo build --locked --manifest-path "$root/de/Cargo.toml" -p hearth-daemon
        cargo_test --manifest-path "$root/de/Cargo.toml" --workspace
        flutter_test "$root/de/shell"
        flutter_test "$root/de/settings"
    fi
done
# The firewall against real packets, in namespaces of its own.
if grep -qx forge-firewall <<<"$built"; then
    echo "==> the firewall's tests"
    as_builder "$root/packages/forge-firewall/test/run.sh" || failed+=("the firewall's tests")
fi
# The updater's tests act as root in a namespace of their own.
echo "==> the updater's tests"
as_builder unshare -rm cargo test --locked --no-fail-fast --manifest-path "$root/apps/rekindle/Cargo.toml" --all-features --workspace ||
    failed+=("the updater's tests")

if ((${#failed[@]})); then
    printf '==> FAILED: %s\n' "${failed[@]}" >&2
    exit 1
fi

# The container is root's; the runner has to be able to read the result.
chmod -R a+rX /work/dist
