#!/usr/bin/env bash
# The one-time bridge from a hand-installed ForgeDE to updates over the air.
# Builds three local packages into de/target/bridge/pkgs; installs nothing:
#   forgede 1.9       the desktop's files exactly as they are on this computer,
#                     so that pacman owns them and an update replaces them
#   forge-bridge 1.9  a small Updates window, and the way the home folder is
#                     put back after going back from 2.0
#   rekindle 1.9      the updater
# Hearth replaces the first two. Run it as yourself, no root. Then
# utils/bridge/install-bridge.sh.
#
# For testing: FORGE_ROOT puts every system path under another folder,
# FORGE_BRIDGE_OUT the build, FORGE_BRIDGE_DATA takes feed and keys/ from
# another folder, FORGE_BRIDGE_REKINDLE a folder with a built rekindle.
set -euo pipefail
shopt -s nullglob globstar dotglob
export LC_ALL=C.UTF-8

B="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO="$(cd "$B/../.." && pwd)"
ROOT="${FORGE_ROOT:-}"
ROOT="${ROOT%/}"
OUT="${FORGE_BRIDGE_OUT:-$REPO/de/target/bridge}"

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nStopped: %b\n' "$*" >&2; exit 1; }
((EUID != 0)) || [[ -n $ROOT ]] || die "run it without sudo"
pm() { pacman ${ROOT:+--dbpath "$ROOT/var/lib/pacman"} "$@"; }

! pm -Qq hearth >/dev/null 2>&1 || die "this computer already has Hearth; there is nothing to bridge"
! pm -Qq forgede >/dev/null 2>&1 || die "the bridge is already installed"

mkdir -p "$OUT"
# A folder of its own each run: nothing of an earlier one gets in.
W="$(mktemp -d "$OUT/build.XXXXXX")"
mkdir -p "$W"/{forgede/tree,forge-bridge/tree,rekindle,src,pkgs}

# ---------------------------------------------------------------- the files ---
say "The old desktop's files"
declare -A owned=() ours=()
while read -r _ p; do
    p=${p#"$ROOT"}
    owned[${p#/}]=1
done < <(pm -Ql)
while read -r line; do
    [[ -n $line && $line != \#* ]] || continue
    for f in "${ROOT:-}"/$line; do
        [[ -L $f || -f $f ]] || continue
        f=${f#"${ROOT:-}"/}
        [[ -n ${owned[$f]:-} || $f == *.bak ]] || ours[$f]=1
    done
done <"$B/files.txt"
[[ -n ${ours[usr/bin/forge-comp]:-} && -n ${ours[usr/bin/forgede-session]:-} ]] ||
    die "no hand-installed ForgeDE here (usr/bin/forge-comp, forgede-session)"
printf '%s\n' "${!ours[@]}" | sort >"$W/pkgs/files"
echo "Packed into forgede 1.9 ($(wc -l <"$W/pkgs/files") files; list: $OUT/pkgs/files)"
sed -E 's,^(usr/(lib|share)/[^/]+(/[^/]+)?)/.*,\1/...,' "$W/pkgs/files" | sort | uniq -c

# Everything of Forge's with no owner that stays as it is.
find "$ROOT/usr" "$ROOT/etc" \( -ipath '*forge*' -o -ipath '*meniscus*' \) ! -type d ! -path '*/node_modules/*' 2>/dev/null |
    while IFS= read -r f; do
        f=${f#"$ROOT"/}
        [[ -n ${owned[$f]:-}${ours[$f]:-} ]] || echo "$f"
    done | sort >"$W/pkgs/left" || true
echo
echo "Left alone, not from a package (backups, older installers, things 2.0 has no part in):"
sed -E 's,^(usr/(lib|share)/[^/]+/[^/]+)/.*,\1/...,' "$W/pkgs/left" | sort -u | sed 's,^,  /,'

# Rekindle refuses an update when a file is in the way. Check now against the
# 2.0 packages, where they have been built.
new=("$REPO"/de/target/{release-feed/build,forge-2}/pkgs/*.pkg.tar.zst)
[[ -n $ROOT ]] || ((${#new[@]})) || die "no 2.0 packages to check against: run utils/release.sh or utils/build-forge-2.sh first"
for pkg in "${new[@]}"; do
    while IFS= read -r f; do
        [[ $f != .* && $f != */ ]] || continue
        if [[ (-e $ROOT/$f || -L $ROOT/$f) && -z ${owned[$f]:-}${ours[$f]:-} ]]; then
            die "/$f is in the way of $(basename "$pkg") and would not be packed (utils/bridge/files.txt)"
        fi
    done < <(bsdtar -tf "$pkg")
done

# ------------------------------------------------------------------- source ---
# The last commit, as every package build.
git -C "$REPO" archive HEAD apps/forge_ui apps/rekindle | tar -x -C "$W/src"
cp -r "$B/updates" "$W/src/updates"

# ------------------------------------------------------------------ updates ---
say "The Updates window"
(
    cd "$W/src/updates"
    flutter create --offline --no-pub --platforms=linux --org org.forgeos --project-name forge_updates . >/dev/null
    sed -i 's/^set(APPLICATION_ID .*/set(APPLICATION_ID "org.forgeos.updates")/' linux/CMakeLists.txt
    flutter pub get --offline >/dev/null
    flutter build linux --release >"$OUT/updates.log" 2>&1
) || die "the Updates window did not build: $OUT/updates.log"
bundle=("$W"/src/updates/build/linux/*/release/bundle)

# ----------------------------------------------------------------- packages ---
say "Packages"
umask 022
tar -C "${ROOT:-/}" --no-recursion -cf - -T "$W/pkgs/files" | tar -xpf - -C "$W/forgede/tree"

tree="$W/forge-bridge/tree"
mkdir -p "$tree/usr/lib" "$tree/usr/bin" "$tree/usr/lib/systemd/user/default.target.wants"
cp -r "${bundle[0]}" "$tree/usr/lib/forge-updates"
ln -s /usr/lib/forge-updates/forge_updates "$tree/usr/bin/forge-updates"
# What Rekindle's notification opens.
ln -s forge-updates "$tree/usr/bin/temper"
install -Dm644 "$B/data/org.forgeos.updates.desktop" "$tree/usr/share/applications/org.forgeos.updates.desktop"
install -Dm755 "$REPO/de/session/forge-home-2" "$tree/usr/lib/forge-bridge/forge-home-2"
install -Dm644 "$B/data/forge-home-back.service" "$tree/usr/lib/systemd/user/forge-home-back.service"
ln -s ../forge-home-back.service "$tree/usr/lib/systemd/user/default.target.wants/"
cp "$B/data/forge-bridge.install" "$W/forge-bridge/"

pkgbuild() { # name, description, extra line
    cat >"$W/$1/PKGBUILD" <<PKG
pkgname=$1
pkgver=1.9
pkgrel=1
pkgdesc="$2"
arch=('x86_64')
license=('GPL-3.0-or-later')
options=('!strip' '!debug')
$3
package() {
    cp -dR --preserve=mode,timestamps "\$startdir/tree/." "\$pkgdir/"
}
PKG
}
pkgbuild forgede "The ForgeDE installed by hand on this computer, now owned by pacman" ""
pkgbuild forge-bridge "From the hand-installed ForgeDE to updates over the air" "install=forge-bridge.install
depends=('rekindle')"

build() { # package folder
    (cd "$W/$1" && PKGDEST="$W/pkgs" BUILDDIR="$W/$1/work" makepkg --nodeps --force) >"$OUT/$1.log" 2>&1 ||
        die "$1 did not build: $OUT/$1.log"
}
build forgede
build forge-bridge

# Rekindle from its own PKGBUILD, numbered below the 2.0 release's so that the
# update replaces it.
cp -r "$W/src/apps/rekindle/." "$W/rekindle/"
sed -i 's/^pkgver=.*/pkgver=1.9/; /^check() {/,/^}/d' "$W/rekindle/PKGBUILD"
if [[ -n ${FORGE_BRIDGE_DATA:-} ]]; then
    cp "$FORGE_BRIDGE_DATA/feed" "$W/rekindle/data/feed"
    mv "$W/rekindle/data/keys" "$W/rekindle/data/keys.real"
    cp -r "$FORGE_BRIDGE_DATA/keys" "$W/rekindle/data/keys"
fi
if [[ -n ${FORGE_BRIDGE_REKINDLE:-} ]]; then
    sed -i '/^build() {/,/^}/d; s,local out=build/cargo/release,local out='"$FORGE_BRIDGE_REKINDLE"',' "$W/rekindle/PKGBUILD"
fi
build rekindle
(cd "$W/pkgs" && sha256sum -- *.pkg.tar.zst >SHA256SUMS)

# Only a whole build takes the last one's place.
[[ ! -e $OUT/pkgs ]] || mv "$OUT/pkgs" "$W/earlier-pkgs"
mv "$W/pkgs" "$OUT/pkgs"
say "Built in $OUT/pkgs. Next: utils/bridge/install-bridge.sh --dry-run"
