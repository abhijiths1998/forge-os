#!/usr/bin/env bash
# Builds what utils/install-forge-2.sh installs: Hearth and every app, as the
# same packages the ISO gets (makepkg, no install, no root), from the last
# commit, into de/target/forge-2/.
#
#   utils/build-forge-2.sh              everything but the two editors
#   utils/build-forge-2.sh --with-editors   Smithy and Drophammer too
#   utils/build-forge-2.sh etch smelter only these (packages names)
#
# FORGE_2_REUSE=1 keeps packages already built from the same commit.
# Uncommitted changes are not built. Dependencies are not installed or checked
# (--nodeps): a missing build tool shows as a failed build.
set -euo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${FORGE_2_OUT:-$ROOT/de/target/forge-2}"
src="$OUT/src" work="$OUT/work" pkgs="$OUT/pkgs"
head="$(git -C "$ROOT" rev-parse HEAD)"

all=(hearth prospector ingot etch daymark bloomery firebrand-daemon firebrand forge-games cinder
     hallmark patina quench firesteel firstheat meniscus tongs bellows striker forge-search diecast weld smelter
     anvil mould stockpile foundry forge-tier forge-groups forge-start forge-login forge-firewall rekindle mettle forge-keyring)
# The editors need Neovim and Emacs to build, so only when asked for.
editors=(smithy drophammer)
case "${1:-}" in
    "") want=("${all[@]}") ;;
    --with-editors)
        (($# == 1)) || { echo "--with-editors goes alone" >&2; exit 1; }
        want=("${all[@]}" "${editors[@]}")
        ;;
    -*) echo "unknown option $1 (--with-editors, or package names)" >&2; exit 1 ;;
    *) want=("$@") ;;
esac
# makepkg is told not to check dependencies, so say what is missing up front.
for n in "${want[@]}"; do
    case $n in
        smithy) tools="nvim:neovim tree-sitter:tree-sitter-cli" ;;
        drophammer) tools="emacs:emacs-wayland" ;;
        *) continue ;;
    esac
    for t in $tools; do
        command -v "${t%:*}" >/dev/null ||
            { echo "$n needs ${t#*:} to build: sudo pacman -S --needed ${t#*:}" >&2; exit 1; }
    done
done

mkdir -p "$pkgs" "$OUT/sources" "$work"
rm -rf "$src"
mkdir -p "$src"
git -C "$ROOT" archive HEAD apps packages games de docs/terminal-palette-vectors.json \
    profile/airootfs/usr/local/bin/forge-theme-sync | tar -x -C "$src"

# The same layout apps/build-packages.sh makes: apps under apps/, as in the repo,
# with the code they share by relative path beside them. Build output of an earlier
# run stays (build/, src/), so a rebuild is quick.
# A file that did not change keeps its time: install.sh refuses a build older
# than its sources, and building one package must not do that to the others.
copy() {
    local f
    mkdir -p "$2"
    while IFS= read -r -d '' f; do
        if cmp -s "$1/$f" "$2/$f"; then touch -r "$2/$f" "$1/$f"; else touch "$1/$f"; fi
    done < <(cd "$1" && find . -type f -print0)
    cp -r --preserve=timestamps "$1/." "$2/"
}
copy "$src/de" "$work/de"
install -Dm755 "$src/profile/airootfs/usr/local/bin/forge-theme-sync" "$work/de/session/bin/forge-theme-sync"
for d in forge_ui common forge_widget_kit daymark; do copy "$src/apps/$d" "$work/apps/$d"; done
copy "$src/games" "$work/games"
install -m644 "$src/docs/terminal-palette-vectors.json" "$work/palette-vectors.json"

# With FORGE_2_REUSE=1: whether pkgs/ has this package from this very commit, for
# this version of Forge, with the number release.sh wants and unchanged since.
built_already() { # name
    local p rel
    [[ -f $pkgs/$1.head && $(<"$pkgs/$1.head") == "$head ${FORGE_VERSION:-}" ]] || return 1
    rel=$(awk -v n="$1" '$1 == n { print $2 }' "${REKINDLE_PKGRELS:-/dev/null}")
    for p in "$pkgs"/*.pkg.tar.zst; do
        [[ $(bsdtar -xOqf "$p" .PKGINFO | sed -n 's/^pkgname = //p') == "$1" ]] || continue
        [[ -z $rel || $(bsdtar -xOqf "$p" .PKGINFO | sed -n 's/^pkgver = .*-//p') == "$rel" ]] || return 1
        (cd "$pkgs" && grep -F "  ${p##*/}" SHA256SUMS | sha256sum --status --strict -c -) || return 1
        return 0
    done
    return 1
}

failed=()
for name in "${want[@]}"; do
    dir="$src/apps/$name" at="$work/apps/$name"
    [[ -f $dir/PKGBUILD ]] || dir="$src/packages/$name" at="$work/$name"
    [[ -f $dir/PKGBUILD ]] || { echo "no package $name" >&2; exit 1; }
    if [[ ${FORGE_2_REUSE:-0} == 1 ]] && built_already "$name"; then
        echo "==> $name: built from ${head:0:12} already"
        continue
    fi
    copy "$dir" "$at"
    echo "==> building $name from ${head:0:12}"
    rm -f "$pkgs/$name".head
    if (cd "$at" &&
        FORGE_PALETTE_VECTORS="$work/palette-vectors.json" PKGDEST="$OUT/new" SRCDEST="$OUT/sources" \
        makepkg --noconfirm --nodeps --force) >"$OUT/$name.log" 2>&1; then
        for old in "$pkgs"/*.pkg.tar.zst; do
            [[ $(bsdtar -xOf "$old" .PKGINFO | sed -n 's/^pkgname = //p') == "$name" ]] && rm "$old"
        done
        mv "$OUT/new"/*.pkg.tar.zst "$pkgs/"
        echo "$head ${FORGE_VERSION:-}" >"$pkgs/$name.head"
        echo "    ok"
    else
        failed+=("$name")
        echo "    FAILED, see $OUT/$name.log"
    fi
    rm -rf "$OUT/new"
done
built=("$pkgs"/*.pkg.tar.zst)
(( ${#built[@]} == 0 )) || (cd "$pkgs" && sha256sum -- *.pkg.tar.zst >SHA256SUMS)
(( ${#failed[@]} == 0 )) || { echo "failed: ${failed[*]}" >&2; exit 1; }
