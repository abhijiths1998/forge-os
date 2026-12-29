#!/usr/bin/env bash
# Installs what make-bridge.sh built, with one `sudo pacman -U`. The desktop
# looks and works as before and nothing is restarted.
#
#   utils/bridge/install-bridge.sh             show, ask, install
#   utils/bridge/install-bridge.sh --dry-run   show only
#   utils/bridge/install-bridge.sh --undo      take the bridge out again (only
#                                              before the update to 2.0)
# For testing: FORGE_ROOT, FORGE_BRIDGE_OUT.
set -euo pipefail
shopt -s nullglob
export LC_ALL=C.UTF-8

REPO="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"
ROOT="${FORGE_ROOT:-}"
ROOT="${ROOT%/}"
OUT="${FORGE_BRIDGE_OUT:-$REPO/de/target/bridge}/pkgs"

die() { printf '\nStopped: %b\n' "$*" >&2; exit 1; }
ask() { local a; read -r -p "$1 [y/N] " a || a=""; [[ "$a" == [yY]* ]]; }
((EUID != 0)) || [[ -n $ROOT ]] || die "run it without sudo"
opts=()
[[ -z $ROOT ]] || opts=(--root "$ROOT" --dbpath "$ROOT/var/lib/pacman" --logfile "$ROOT/var/log/pacman.log"
    --cachedir "$ROOT/var/cache/pacman/pkg")
pm() { pacman "${opts[@]}" "$@"; }

mode=${1:-install}
case $mode in
    install | --dry-run | --undo) ;;
    *) die "unknown option $mode (--dry-run or --undo)" ;;
esac
[[ ! -e $ROOT/var/lib/pacman/db.lck ]] || die "pacman is busy (or was killed: $ROOT/var/lib/pacman/db.lck)"

if [[ $mode == --undo ]]; then
    ! pm -Qq hearth >/dev/null 2>&1 || die "Forge 2.0 is installed: use \"Go back\" in Updates instead"
    pm -Qq forgede >/dev/null 2>&1 || die "the bridge is not installed"
    echo "Takes out the updater (rekindle) and the Updates window (forge-bridge)."
    echo "pacman forgets the package forgede; the desktop's own files stay, as before."
    ask "Undo the bridge?" || exit 0
    # --dbonly: only the record goes, no file of the desktop.
    sudo pacman "${opts[@]}" -Rdd --dbonly --noconfirm forgede
    sudo pacman "${opts[@]}" -R --noconfirm forge-bridge rekindle
    echo "Undone. Rekindle's notes in /var/lib/rekindle are left; they do nothing."
    exit 0
fi

[[ -f $OUT/SHA256SUMS ]] || die "nothing built. Run: utils/bridge/make-bridge.sh"
(cd "$OUT" && sha256sum --quiet -c SHA256SUMS) || die "a built package is damaged: build it again"
! pm -Qq hearth >/dev/null 2>&1 || die "this computer already has Hearth"
! pm -Qq forgede >/dev/null 2>&1 || die "the bridge is already installed"
pkgs=("$OUT"/*.pkg.tar.zst)

# Only files that are there already may be taken over, and only unchanged ones.
over=() changed=()
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for p in "$OUT"/forgede-*.pkg.tar.zst; do bsdtar -xf "$p" -C "$tmp" -T "$OUT/files"; done
while IFS= read -r f; do
    over+=(--overwrite "$f")
    if [[ -L $ROOT/$f ]]; then
        [[ $(readlink "$ROOT/$f") == "$(readlink "$tmp/$f")" ]] || changed+=("/$f")
    else
        cmp -s "$ROOT/$f" "$tmp/$f" || changed+=("/$f")
    fi
done <"$OUT/files"
((${#changed[@]} == 0)) || die "these changed since make-bridge.sh ran; run it again:\n$(printf '  %s\n' "${changed[@]}")"

echo "Installs: ${pkgs[*]##*/}"
echo "Takes over, unchanged, $(wc -l <"$OUT/files") files of the desktop:"
sed 's,^,  /,' "$OUT/files"
echo "Adds:"
for p in "$OUT"/forge-bridge-*.pkg.tar.zst "$OUT"/rekindle-*.pkg.tar.zst; do
    bsdtar -tf "$p" | grep -v '^\.\|/$\|forge-updates/' | sed 's,^,  /,'
done
echo "  /usr/lib/forge-updates/ (the window's files), /var/lib/rekindle/{bridge,state.json}"
echo "Nothing is restarted. Forge 2.0 then arrives in Updates; --undo takes this out."
[[ $mode != --dry-run ]] || { echo; echo "Dry run: nothing was changed."; exit 0; }
ask "Install now?" || exit 0
sudo pacman "${opts[@]}" -U --noconfirm "${over[@]}" "${pkgs[@]}"
echo "Done. \"Updates\" is in the menu."
