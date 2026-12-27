#!/usr/bin/env bash
# The shell copies of the old-data rule (docs/RENAME-MAP.md): each script's
# app_path function, run against only the old folder, only the new one, both,
# neither, and an old one that is a link.
set -eu
cd "$(dirname "$0")/.."
fail=0
for script in apps/etch/bin/etch-rec apps/etch/packaging/install-linux.sh \
    packages/smithy/smithy packages/drophammer/drophammer; do
    fn=$(sed -n '/^app_path() {/,/^}/p' "$script")
    [ -n "$fn" ] || { echo "$script: no app_path"; fail=1; continue; }
    shell=sh
    head -n1 "$script" | grep -q bash && shell=bash
    d=$(mktemp -d)
    check() {  # $1 = case, $2 = expected folder
        got=$("$shell" -c "set -eu
$fn
app_path \"\$1\" new old" _ "$d")
        [ "$got" = "$d/$2" ] || { echo "$script: $1: got $got, wanted $2"; fail=1; }
    }
    check neither new
    [ -e "$d/new" ] && { echo "$script: it made a folder"; fail=1; }
    mkdir "$d/old"
    check "only old" old
    [ -e "$d/new" ] && { echo "$script: it made a folder"; fail=1; }
    mkdir "$d/new"
    check both new
    rmdir "$d/old"
    check "only new" new
    rmdir "$d/new"
    mkdir "$d/elsewhere"
    ln -s elsewhere "$d/old"
    check "old is a link" old
    rm "$d/old"
    ln -s not-mounted "$d/old"
    check "old is a dangling link" old
    rm "$d/old"
    rmdir "$d/elsewhere" "$d"
done
[ "$fail" = 0 ] && echo "app_path: ok"
exit "$fail"
