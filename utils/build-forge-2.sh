#!/usr/bin/env bash
# Builds what utils/install-forge-2.sh installs: Hearth and every app, as the
# same packages the ISO gets (makepkg, no install, no root), from the last
# commit, into de/target/forge-2/.
#
#   utils/build-forge-2.sh              everything
#   utils/build-forge-2.sh etch smelter only these (packages names)
#
# Uncommitted changes are not built. Dependencies are not installed or checked
# (--nodeps): a missing build tool shows as a failed build.
set -euo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${FORGE_2_OUT:-$ROOT/de/target/forge-2}"
src="$OUT/src" work="$OUT/work" pkgs="$OUT/pkgs"
head="$(git -C "$ROOT" rev-parse HEAD)"

all=(hearth prospector ingot etch daymark bloomery firebrand-daemon firebrand forge-games cinder
     hallmark patina quench firesteel firstheat meniscus tongs bellows striker diecast weld smelter
     smithy drophammer)
want=("$@")
(( ${#want[@]} )) || want=("${all[@]}")

mkdir -p "$pkgs" "$OUT/sources" "$work"
rm -rf "$src"
mkdir -p "$src"
git -C "$ROOT" archive HEAD apps packages games de docs/terminal-palette-vectors.json \
    profile/airootfs/usr/local/bin/forge-theme-sync | tar -x -C "$src"

# The same layout apps/build-packages.sh makes: apps under apps/, as in the repo,
# with the code they share by relative path beside them. Build output of an earlier
# run stays (build/, src/), so a rebuild is quick.
copy() { mkdir -p "$2"; cp -r "$1/." "$2/"; }
copy "$src/de" "$work/de"
install -Dm755 "$src/profile/airootfs/usr/local/bin/forge-theme-sync" "$work/de/session/bin/forge-theme-sync"
for d in forge_ui common forge_widget_kit daymark; do copy "$src/apps/$d" "$work/apps/$d"; done
copy "$src/games" "$work/games"
install -m644 "$src/docs/terminal-palette-vectors.json" "$work/palette-vectors.json"

failed=()
for name in "${want[@]}"; do
    dir="$src/apps/$name" at="$work/apps/$name"
    [[ -f $dir/PKGBUILD ]] || dir="$src/packages/$name" at="$work/$name"
    [[ -f $dir/PKGBUILD ]] || { echo "no package $name" >&2; exit 1; }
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
        echo "$head" >"$pkgs/$name.head"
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
