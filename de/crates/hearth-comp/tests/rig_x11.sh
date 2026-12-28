#!/usr/bin/env bash
# The rules for X11 windows of boxed apps, against a real XWayland of the
# test's own: its own /tmp and network (so no X server but that one is in
# reach), real boxes made with bubblewrap. Run it through the forge sandbox:
#   safe crates/hearth-comp/tests/rig_x11.sh [filter]
set -eu
cd "$(dirname "$0")/.."
# Built outside, where crates can be fetched and /tmp is the usual one.
cargo test --no-run -q
exec bwrap --dev-bind / / --unshare-net --tmpfs /tmp --die-with-parent \
  bash -c 'mkdir -m 1777 /tmp/.X11-unix && FORGE_X11_RIG=1 cargo test --offline -q "sandbox_tests::x11::${1:-}" -- --ignored --test-threads=1' _ "${1:-}"
