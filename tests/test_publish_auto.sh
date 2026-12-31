#!/usr/bin/env bash
# utils/publish.sh auto, with stand-ins for GitHub and for release.sh.
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
bad=0
ok() { if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: wanted '$3', got '$2'"; bad=1; fi; }
has() { if grep -qF -- "$2" "$T/out"; then echo "ok   $1"; else echo "FAIL $1: no '$2' in:"; cat "$T/out"; bad=1; fi; }

mkdir -p "$T/bin" "$T/root/usr/local/lib/forge-publish"
printf '#!/bin/sh\n' >"$T/root/usr/local/lib/forge-publish/helper"
chmod +x "$T/root/usr/local/lib/forge-publish/helper"
# gh: runs/N is what the Nth question about builds gets (the last one stays).
cat >"$T/bin/gh" <<'G'
#!/usr/bin/env bash
case "$1 $2" in
    "run list") n=$(($(cat "$T/n" 2>/dev/null || echo 0) + 1)); echo $n >"$T/n"
        while [[ ! -f $T/runs/$n && $n -gt 1 ]]; do n=$((n - 1)); done
        [[ ! -f $T/move ]] || { rm "$T/move"; git -C "$T/repo" -c user.name=a -c user.email=a@b commit -q --allow-empty -m more; }
        cat "$T/runs/$n" ;;
    "release view") [[ -f $T/out-already ]] && echo false || exit 1 ;;
    "workflow run") [[ ! -f $T/no-iso ]] || exit 1; echo "$*" >>"$T/iso" ;;
    "release download") [[ -f $T/feed ]] && cat "$T/feed" || exit 1 ;;
esac
G
cat >"$T/bin/release" <<'G'
#!/usr/bin/env bash
echo "$*" >>"$T/released"; [[ ! -f $T/refuse ]] || { echo "release: the password was not given: nothing was signed" >&2; exit 1; }
echo '{"version":"9.1"}' >"$T/feed"
G
printf '#!/bin/sh\necho "$*" >>"$T/told"\n' >"$T/bin/notify-send"
chmod +x "$T/bin/"*
export T FORGE_GITHUB_REPO=test/forge FORGE_PUBLISH_TEST_BIN=$T/bin FORGE_PUBLISH_TEST_ROOT=$T/root

fresh() { # each argument: what the next question gets, "none" or "status/conclusion/url"
    rm -rf "$T/repo" "$T/origin" "$T/runs" "$T"/{n,feed,released,told,refuse,move,out-already,iso,no-iso}; mkdir -p "$T/runs"
    git init -q --bare "$T/origin"; git init -q -b rc "$T/repo"
    mkdir -p "$T/repo/utils" "$T/repo/docs/releases"
    cp "$SRC/utils/publish.sh" "$T/repo/utils/"; echo "New: a thing." >"$T/repo/docs/releases/9.1.txt"
    (cd "$T/repo" && git add . && git -c user.name=a -c user.email=a@b commit -qm one && git remote add origin "$T/origin" && git push -q origin rc)
    local i=0 r s c u
    for r in "$@"; do
        i=$((i + 1)); IFS=/ read -r s c u <<<"$r"
        [[ $r != none ]] || { echo '[]' >"$T/runs/$i"; continue; }
        jq -n --arg s "$s" --arg c "$c" --arg u "$u" '[{databaseId:1,status:$s,conclusion:$c,url:$u,displayTitle:"Release build-9.1"}]' >"$T/runs/$i"
    done
}
go() { timeout 60 "$T/repo/utils/publish.sh" auto 9.1 >"$T/out" 2>&1; }
tags() { git -C "$T/origin" tag | tr '\n' ' '; }

fresh none none in_progress//a in_progress//a completed/success/a
go; ok "builds, waits, publishes" $? 0
ok "the build was asked for once" "$(tags)" "build-9.1 "
ok "released once, from GitHub's build" "$(cat "$T/released")" "9.1 --from-github --channel stable --yes"
has "says that it is out" "Forge 9.1 is out."
ok "the ISO is made of the published version" "$(cat "$T/iso")" "workflow run iso.yml --repo test/forge --ref v9.1 -f release=9.1"
ok "the desktop was told twice" "$(wc -l <"$T/told")" 2

fresh completed/success/a
go; ok "a finished build is published at once" "$?$(tags)" 0

fresh completed/success/a; touch "$T/no-iso"
go; ok "an ISO that can't be started does not undo the update" $? 0
has "and says how to start it" "utils/publish.sh iso 9.1"

fresh in_progress//a completed/failure/a
go; ok "a failed build publishes nothing" "$?$(cat "$T/released" "$T/iso" 2>/dev/null)" 1
has "says where to look" "the build on GitHub failed: a"

fresh completed/failure/old completed/failure/old completed/failure/old in_progress//new completed/success/new
go; ok "an earlier failure does not stop a second try" $? 0

fresh none none none
go; ok "a build that never starts ends" "$?$(cat "$T/released" 2>/dev/null)" 1
has "and says so" "GitHub did not start the build"

fresh in_progress//a in_progress//a completed/success/a; touch "$T/move"
go; ok "a new commit in the meantime: nothing is signed" "$?$(cat "$T/released" 2>/dev/null)" 1
has "and says why" "has moved on"

fresh completed/success/a; touch "$T/refuse"
go; ok "no password: not published" $? 1
has "and says why" "the password was not given"

fresh completed/success/a; touch "$T/out-already"
go; ok "a published version is not published again" "$?$(cat "$T/released" 2>/dev/null)" 1

fresh completed/success/a; sed -i 's/^echo .{"version.*//' "$T/bin/release"
go; ok "an update list without it is not a success" $? 1
has "and says so" "the update list says nothing"
exit $bad
