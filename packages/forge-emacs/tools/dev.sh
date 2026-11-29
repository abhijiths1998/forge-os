#!/usr/bin/env bash
# Run Forge Emacs from this checkout: fetches the pinned sources (once),
# builds them into emacs/elpa and emacs/tree-sitter (gitignored), and starts
# it with your real home, so ~/.local/share/forge-emacs is shared with the
# installed one. Extra arguments go to Emacs (-nw, files).
#   tools/dev.sh [--rebuild] [emacs args…]
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
src=${FORGE_EMACS_SRC:-${XDG_CACHE_HOME:-$HOME/.cache}/forge-emacs-src}
if [[ ${1:-} == --rebuild || ! -f $here/emacs/elpa/load-path.txt ]]; then
  [[ ${1:-} == --rebuild ]] && shift
  "$here/tools/fetch.sh" "$src"
  "$here/tools/build.sh" "$src" "$here/emacs"
fi
FORGE_EMACS_ROOT="$here/emacs" exec "$here/forge-emacs" "$@"
