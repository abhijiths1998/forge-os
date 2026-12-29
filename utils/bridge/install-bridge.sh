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
    # Each on its own: an undo that stopped half way can be run again.
    record=() rest=()
    ! pm -Qq forgede >/dev/null 2>&1 || record=(forgede)
    ! pm -Qq forge-bridge >/dev/null 2>&1 || rest+=(forge-bridge)
    # Only the bridge's own updater.
    [[ $(pm -Q rekindle 2>/dev/null || true) != "rekindle 1.9-"* ]] || rest+=(rekindle)
    ((${#record[@]} + ${#rest[@]})) || die "the bridge is not installed"
    echo "Takes out the updater (rekindle) and the Updates window (forge-bridge)."
    echo "pacman forgets the package forgede; the desktop's own files stay, as before."
    ask "Undo the bridge?" || exit 0
    # --dbonly: only the record goes, no file of the desktop.
    ((${#record[@]} == 0)) || sudo pacman "${opts[@]}" -Rdd --dbonly --noconfirm forgede
    ((${#rest[@]} == 0)) || sudo pacman "${opts[@]}" -R --noconfirm "${rest[@]}"
    echo "Undone. Rekindle's notes in /var/lib/rekindle are left; they do nothing."
    exit 0
fi

[[ -f $OUT/SHA256SUMS ]] || die "nothing built. Run: utils/bridge/make-bridge.sh"
! pm -Qq hearth >/dev/null 2>&1 || die "this computer already has Hearth"
! pm -Qq forgede >/dev/null 2>&1 || die "the bridge is already installed"
# Exactly the three that make-bridge.sh lists, and nothing beside them: the
# folder is yours to write, and what is installed runs as root.
listed=() pkgs=()
declare -A file=()
while read -r _ f; do
    f=${f#\*}
    [[ $f == *.pkg.tar.zst && $f != */* && -f $OUT/$f && ! -L $OUT/$f ]] || die "SHA256SUMS names \"$f\": build again"
    listed+=("$f")
done <"$OUT/SHA256SUMS"
(cd "$OUT" && sha256sum --quiet --strict -c SHA256SUMS) || die "a built package is damaged: build it again"
for f in "$OUT"/* "$OUT"/.[!.]* "$OUT"/..?*; do
    n=${f##*/}
    [[ $n == SHA256SUMS || $n == files || $n == left || " ${listed[*]} " == *" $n "* ]] ||
        die "$f does not belong there; remove it or build again"
done
for f in "${listed[@]}"; do
    n=$(bsdtar -xOqf "$OUT/$f" .PKGINFO | sed -n 's/^pkgname = //p')
    [[ $n == forgede || $n == forge-bridge || $n == rekindle ]] || die "$f is the package \"$n\", not part of the bridge"
    [[ -z ${file[$n]:-} ]] || die "two packages named $n: build again"
    file[$n]=$OUT/$f
    pkgs+=("$OUT/$f")
done
((${#file[@]} == 3)) || die "the bridge is forgede, forge-bridge and rekindle: build again"

# Only files that are there already may be taken over, and only unchanged ones.
over=() changed=()
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bsdtar -xf "${file[forgede]}" -C "$tmp" -T "$OUT/files"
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
for p in "${file[forge-bridge]}" "${file[rekindle]}"; do
    bsdtar -tf "$p" | grep -v '^\.\|/$\|forge-updates/' | sed 's,^,  /,'
done
echo "  /usr/lib/forge-updates/ (the window's files), /var/lib/rekindle/{bridge,state.json}"
echo "Nothing is restarted. Forge 2.0 then arrives in Updates; --undo takes this out."
[[ $mode != --dry-run ]] || { echo; echo "Dry run: nothing was changed."; exit 0; }
ask "Install now?" || exit 0
sudo pacman "${opts[@]}" -U --noconfirm "${over[@]}" "${pkgs[@]}"
echo "Done. \"Updates\" is in the menu."
