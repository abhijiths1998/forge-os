#!/usr/bin/env bash
# The tests: the palette against the shared vectors, then the whole config
# against the real tools (skips what isn't installed). Uses a throwaway
# home, so your own state is never touched.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"
emacs --batch -L emacs/lisp -l tests/forge-palette-test.el -f ert-run-tests-batch-and-exit
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
HOME=$home XDG_CONFIG_HOME=$home/.config XDG_DATA_HOME=$home/.local/share XDG_CACHE_HOME=$home/.cache \
CARGO_HOME=${CARGO_HOME:-$HOME/.cargo} RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup} FORGE_EMACS_ROOT=$here/emacs \
  emacs --batch --init-directory="$home/init" -l emacs/early-init.el -l emacs/init.el \
        -l tests/forge-integration-test.el -f ert-run-tests-batch-and-exit
