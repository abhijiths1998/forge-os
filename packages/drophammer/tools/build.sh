#!/usr/bin/env bash
# Builds what Drophammer runs from, out of the pinned sources:
#   OUT/elpa/<name>/...      the Elisp packages, byte-compiled, with a
#                            forge-autoloads.el in each load-path folder
#   OUT/elpa/load-path.txt   those folders, relative to OUT/elpa
#   OUT/tree-sitter/         libtree-sitter-<lang>.so for the *-ts-modes
# plus jinx's spell-check module (jinx-mod.so, against enchant).
#   tools/build.sh SRC OUT     (SRC as tools/fetch.sh or makepkg made it)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
src=$(cd "${1:?usage: build.sh SRC OUT}" && pwd)
out=${2:?usage: build.sh SRC OUT}
mkdir -p "$out"
out=$(cd "$out" && pwd)
rm -rf "$out/elpa" "$out/tree-sitter"
mkdir -p "$out/elpa" "$out/tree-sitter"
: >"$out/elpa/load-path.txt"

while read -r kind name url commit dirs; do
  case $kind in
    el)
      cp -r "$src/$name" "$out/elpa/$name"
      rm -rf "$out/elpa/$name"/{.git,.github,.gitignore}
      IFS=, read -ra ds <<<"$dirs"
      for d in "${ds[@]}"; do
        rel="$name"
        [[ $d != . ]] && rel="$name/$d"
        echo "$rel" >>"$out/elpa/load-path.txt"
      done
      ;;
    grammar)
      g="$src/ts-$name/$dirs"
      files=("$g/parser.c")
      cc=cc
      [[ -f $g/scanner.c ]] && files+=("$g/scanner.c")
      if [[ -f $g/scanner.cc ]]; then files+=("$g/scanner.cc"); cc=c++; fi
      $cc -O2 -fPIC -shared -I"$g" "${files[@]}" -o "$out/tree-sitter/libtree-sitter-$name.so"
      ;;
  esac
done < <(grep -E '^(el|grammar) ' "$here/deps.lock")

# jinx: its C module, built here rather than on first use.
jinx="$out/elpa/jinx"
cc -O2 -fPIC -shared $(pkg-config --cflags enchant-2) "$jinx/jinx-mod.c" \
   -o "$jinx/jinx-mod.so" $(pkg-config --libs enchant-2)

# Links some repositories carry to files they do not ship.
find "$out/elpa" -xtype l -delete

emacs --batch -Q -l "$here/tools/compile.el" "$out/elpa"
