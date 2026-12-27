#!/usr/bin/env bash
# Build and run the security tests, three browsers at a time.
#   tests/run.sh [build-dir] [ctest args...]
set -eu
src=$(cd "$(dirname "$0")/.." && pwd)
build=${1:-$src/build}
[ $# -gt 0 ] && shift
cmake -S "$src" -B "$build" -G Ninja -DFORGE_BROWSER_TESTS=ON >/dev/null
cmake --build "$build"
timeout -k 5 600 ctest --test-dir "$build" -j3 --output-on-failure "$@"
