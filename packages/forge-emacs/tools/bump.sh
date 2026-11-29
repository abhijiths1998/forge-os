#!/usr/bin/env bash
# Moves every Elisp package in deps.lock to the newest commit on its default
# branch (grammars stay at the commits Emacs' own modes ask for). Run
# tools/dev.sh --rebuild and tools/test.sh afterwards, then commit the lock.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
lock="$here/deps.lock"
tmp=$(mktemp)
while IFS= read -r line; do
  read -r kind name url commit dirs <<<"$line"
  if [[ $kind == el ]]; then
    new=$(git ls-remote "$url" HEAD | cut -f1)
    [[ -n $new && $new != "$commit" ]] && echo "$name ${commit:0:10} -> ${new:0:10}" >&2
    echo "el $name $url ${new:-$commit} $dirs"
  else
    echo "$line"
  fi
done <"$lock" >"$tmp"
mv "$tmp" "$lock"
