#!/usr/bin/env bash
# Clones every pinned source in deps.lock into SRC (for development; the
# package gets the same sources from makepkg). Elisp packages land in
# SRC/<name>, grammars in SRC/ts-<name>. Existing clones are moved to the
# pinned commit.
#   tools/fetch.sh SRC
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
src=${1:?usage: fetch.sh SRC}
mkdir -p "$src"
while read -r kind name url commit _; do
  dir="$src/$name"
  [[ $kind == grammar ]] && dir="$src/ts-$name"
  if [[ ! -d $dir/.git ]]; then
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
  fi
  if [[ $(git -C "$dir" rev-parse -q --verify HEAD 2>/dev/null) != "$commit" ]]; then
    git -C "$dir" fetch -q --depth 1 origin "$commit"
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
  fi
done < <(grep -E '^(el|grammar) ' "$here/deps.lock")
