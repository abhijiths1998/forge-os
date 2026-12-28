#!/usr/bin/env bash
# Installs a release build for you alone, under ~/.local. No sudo.
#
#   ./install-local.sh          build first (see README.md), then run this
#   ./install-local.sh --undo   removes exactly what it put there
#
# Your backups and Stockpile's settings are never touched.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bundle="${STOCKPILE_BUNDLE:-$here/build/linux/x64/release/bundle}"
core="${STOCKPILE_CORE:-$here/build/cargo/release/stockpile-core}"
prefix="${HOME:?HOME is not set}/.local"
lib="$prefix/lib/stockpile"
bin="$prefix/bin/stockpile"
share="${XDG_DATA_HOME:-$prefix/share}"
desktop="$share/applications/org.forgeos.stockpile.desktop"
icons="$share/icons/hicolor"
marker="$lib/.installed-by-install-local"

die() { echo "install-local.sh: $*" >&2; exit 1; }

remove() {
    [[ -f $marker ]] || die "$lib was not installed by this script; left alone"
    [[ -L $bin && $(readlink "$bin") == "$lib/stockpile" ]] && rm -f "$bin"
    rm -f "$desktop"
    find "$icons" -type f -name 'org.forgeos.stockpile.*' -delete 2>/dev/null || true
    rm -rf "$lib"
}

case ${1:-} in
--undo)
    [[ -e $lib ]] || { echo "Stockpile is not installed here."; exit 0; }
    remove
    echo "Stockpile was removed."
    exit 0
    ;;
"") ;;
*) die "unknown option $1 (only --undo)" ;;
esac

[[ -x $bundle/stockpile && -x $core ]] || die "no release build found. See README.md, 'Building'."
command -v git >/dev/null || die "git is not installed"
[[ -e $bin && ! -L $bin ]] && die "$bin exists and is not ours; left alone"
if [[ -e $lib ]]; then
    remove
fi

mkdir -p "$lib" "$prefix/bin" "$(dirname "$desktop")" "$icons"
cp -r "$bundle/." "$lib/"
install -m755 "$core" "$lib/stockpile-core"
: >"$marker"
ln -sfn "$lib/stockpile" "$bin"
# The full path, so it starts even where ~/.local/bin is not in PATH.
sed "s|^Exec=stockpile$|Exec=\"$lib/stockpile\"|" "$here/data/org.forgeos.stockpile.desktop" >"$desktop"
cp -r "$here/data/icons/hicolor/." "$icons/"
echo "Installed. Start it from your application menu, or run: $bin"
