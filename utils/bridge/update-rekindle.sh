#!/usr/bin/env bash
# A newer updater for a computer that has the bridge, before it goes to 2.0:
# builds only rekindle from the last commit as 1.9 with the next pkgrel, checks
# it, shows it, asks, and installs that one package with `sudo pacman -U`.
# Run it as yourself, no root.
#
#   utils/bridge/update-rekindle.sh             build, show, ask, install
#   utils/bridge/update-rekindle.sh --dry-run   build and show only
# For testing: FORGE_ROOT, FORGE_BRIDGE_OUT, FORGE_BRIDGE_REKINDLE (a folder
# with a built rekindle, as in make-bridge.sh).
set -euo pipefail
export LC_ALL=C.UTF-8

REPO="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"
ROOT="${FORGE_ROOT:-}"
ROOT="${ROOT%/}"
OUT="${FORGE_BRIDGE_OUT:-$REPO/de/target/bridge}"

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nStopped: %b\n' "$*" >&2; exit 1; }
((EUID != 0)) || [[ -n $ROOT ]] || die "run it without sudo"
opts=()
[[ -z $ROOT ]] || opts=(--root "$ROOT" --dbpath "$ROOT/var/lib/pacman" --logfile "$ROOT/var/log/pacman.log"
    --cachedir "$ROOT/var/cache/pacman/pkg")
pm() { pacman "${opts[@]}" "$@"; }

mode=${1:-install}
[[ $mode == install || $mode == --dry-run ]] || die "unknown option $mode (--dry-run)"
[[ ! -e $ROOT/var/lib/pacman/db.lck ]] || die "pacman is busy (or was killed: $ROOT/var/lib/pacman/db.lck)"
[[ ! -L $ROOT/system-update ]] || die "an update is waiting for a restart: cancel it in Updates, or restart first"
read -r _ have < <(pm -Q rekindle 2>/dev/null) || die "rekindle is not installed: utils/bridge/make-bridge.sh"
[[ $have =~ ^1\.9-([0-9]+)$ ]] || die "rekindle $have is not the bridge's: from 2.0 on it updates itself"
next="1.9-$((BASH_REMATCH[1] + 1))"

mkdir -p "$OUT"
W="$(mktemp -d "$OUT/rekindle.XXXXXX")"
mkdir "$W/src" "$W/pkg"

say "rekindle $next, from the last commit: $(git -C "$REPO" log -1 --format='%h %s')"
[[ -z $(git -C "$REPO" status --porcelain -- apps/rekindle) ]] ||
    echo "Note: changes in apps/rekindle that are not committed are not in it."
git -C "$REPO" archive HEAD apps/rekindle | tar -x -C "$W/src"
src="$W/src/apps/rekindle"
sed -i "s/^pkgver=.*/pkgver=1.9/; s/^pkgrel=.*/pkgrel=${next#*-}/; /^check() {/,/^}/d" "$src/PKGBUILD"
if [[ -n ${FORGE_BRIDGE_REKINDLE:-} ]]; then
    sed -i '/^build() {/,/^}/d; s,local out=build/cargo/release,local out='"$FORGE_BRIDGE_REKINDLE"',' "$src/PKGBUILD"
fi
(cd "$src" && env -u FORGE_VERSION PKGDEST="$W/pkg" BUILDDIR="$W/work" makepkg --nodeps --force) >"$W/build.log" 2>&1 ||
    die "it did not build: $W/build.log"

# ------------------------------------------------------------------- checks ---
pkg="$W/pkg/rekindle-$next-x86_64.pkg.tar.zst"
[[ -f $pkg ]] || die "no package came out: $W/build.log"
mkdir "$W/tree"
bsdtar -xf "$pkg" -C "$W/tree"
for f in usr/bin/rekindle usr/lib/rekindle/rekindle-root; do
    [[ -x $W/tree/$f ]] || die "$f is missing from the package"
done
[[ $(<"$W/tree/usr/share/rekindle/version") == 1.9 ]] || die "the package does not say it is Forge 1.9"
for f in data/feed data/keys/forge.pub; do
    to=usr/share/rekindle/${f#data/}
    git -C "$REPO" show "HEAD:apps/rekindle/$f" | cmp -s - "$W/tree/$to" || die "/$to is not the committed one"
done
changed=()
while read -r _ path; do
    f=${path#"$ROOT"/}
    f=${f#/}
    [[ $f != */ ]] || continue
    [[ -e $W/tree/$f || -L $W/tree/$f ]] || die "the new package would take /$f away"
    if [[ -L $W/tree/$f ]]; then
        [[ $(readlink "$W/tree/$f") == "$(readlink "$ROOT/$f")" ]] || changed+=("/$f")
    else
        cmp -s "$W/tree/$f" "$ROOT/$f" || changed+=("/$f")
    fi
done < <(pm -Ql rekindle)

say "rekindle $have -> $next ($(du -h "$pkg" | cut -f1)): $pkg"
echo "Files that change:"
printf '  %s\n' "${changed[@]:-none}"
[[ $mode == install ]] || { echo "Dry run: nothing was installed."; exit 0; }
a=""
read -r -p "Install it? [y/N] " a || true
[[ $a == [yY]* ]] || exit 0
sudo pacman "${opts[@]}" -U --noconfirm "$pkg"
echo "Done. Look for updates again in Updates."
