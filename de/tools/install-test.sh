#!/usr/bin/env bash
# install.sh into a throwaway DESTDIR: every file lands, a left-over KWin session
# is removed, and anything missing or stale is refused before a
# single file is written. Build first: just build.
#   tools/install-test.sh
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
W=${FORGE_NESTED_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/forge-install.XXXXXX")}
t="${CARGO_TARGET_DIR:-$D/target}/release"
failed=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; }

# What an earlier install's KWin session left behind.
old=(bin/forgede-kwin-session bin/forge-kwin share/wayland-sessions/forgede-kwin.desktop
    share/applications/org.forgeos.kwin.desktop lib/qt6/plugins/org.kde.kdecoration3/org.forgeos.decoration.so
    share/plasma/shells/org.forgeos.lockscreen/metadata.json)
for f in "${old[@]}"; do install -D /dev/null "$W/root/usr/$f"; done
if "$D/tools/install.sh" /usr "$W/root" >"$W/install.log" 2>&1; then
    pass "install.sh into a DESTDIR"
else
    fail "install.sh: $(tail -3 "$W/install.log")"
fi
r=$W/root/usr
# installed file = source file
same() { if cmp -s "$1" "$2"; then return 0; else echo "     differs or missing: $2"; return 1; fi; }
ok=1
for b in forge-comp forge-daemon forgectl forge-portal forge-fetch forge-livewall; do
    same "$t/$b" "$r/bin/$b" && [[ -x $r/bin/$b ]] || ok=0
done
((ok)) && pass "all 6 binaries, executable" || fail "binaries"

same "$D/../profile/airootfs/usr/local/bin/forge-theme-sync" "$r/bin/forge-theme-sync" && [[ -x $r/bin/forge-theme-sync ]] &&
    pass "theme sync" || fail "theme sync"

ok=1
for f in "${old[@]}" share/plasma/shells/org.forgeos.lockscreen; do
    [[ ! -e $r/$f ]] || { echo "     left behind: $f"; ok=0; }
done
((ok)) && pass "an earlier install's KWin session is removed" || fail "old KWin files"

diff -rq "$D/session/wallpapers/ForgeStillWater" "$r/share/wallpapers/ForgeStillWater" >/dev/null &&
    pass "the Still Water wallpaper" || fail "wallpaper"

ok=1
same "$D/session/forgede-session" "$r/bin/forgede-session" || ok=0
same "$D/session/forgede.desktop" "$r/share/wayland-sessions/forgede.desktop" || ok=0
for u in "$D"/session/systemd/*; do same "$u" "$r/lib/systemd/user/$(basename "$u")" || ok=0; done
for app in shell settings; do
    diff -rq "$D/$app/build/linux/x64/release/bundle" "$r/lib/forgede/$app" >/dev/null || ok=0
done
for f in etc/pam.d/forge-lock etc/gamemode.ini usr/bin/forge-gpu-env usr/bin/forge-logout usr/bin/forge-record \
    usr/share/xdg-desktop-portal/portals/forge.portal usr/bin/forge-de-settings; do
    [[ -e $W/root/$f || -L $W/root/$f ]] || { echo "     missing $f"; ok=0; }
done
((ok)) && pass "the ForgeDE session: its files all there" || fail "session"

# Refusals, each on a copy of the build so the real one is never touched.
refuses() { # what, CARGO_TARGET_DIR
    rm -rf "$W/no"
    if CARGO_TARGET_DIR=$2 "$D/tools/install.sh" /usr "$W/no" >"$W/refuse.log" 2>&1; then
        fail "$1: installed anyway"
    elif [[ -e $W/no ]]; then
        fail "$1: refused, but had already written files"
    elif grep -q "missing or older than its sources" "$W/refuse.log"; then
        pass "refuses $1, writing nothing"
    else
        fail "$1: $(tail -2 "$W/refuse.log")"
    fi
}
mkdir -p "$W/target/release"
cp -p "$t"/forge-{comp,daemon,portal,fetch,livewall}{,.d} "$t"/forgectl{,.d} "$W/target/release/"
rm "$W/target/release/forge-comp"
refuses "a missing binary" "$W/target"
cp -p "$t/forge-comp" "$W/target/release/"
touch -d "2000-01-01" "$W/target/release/forge-comp"
refuses "a stale binary" "$W/target"

# The bundles' age, on a copy of the tree with stand-in bundles.
T=$W/tree/de
mkdir -p "$T/tools" "$W/tree/apps/forge_ui/lib"
cp "$D/tools/install.sh" "$T/tools/"
for f in crates session docs README.md; do ln -s "$D/$f" "$T/$f"; done
ln -s "$D/../profile" "$W/tree/profile"
for app in shell settings; do
    mkdir -p "$T/$app/lib" "$T/$app/build/linux/x64/release/bundle/lib"
    touch -d "2001-01-01" "$T/$app/build/linux/x64/release/bundle/lib/libapp.so"
    touch -d "2003-01-01" "$T/$app/build/linux/x64/release/install_manifest.txt"
    # Changed after libapp.so was written, built again since.
    touch -d "2002-01-01" "$T/$app/lib/main.dart"
done
tree() { CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$D/target} "$T/tools/install.sh" /usr "$W/$1" >"$W/tree.log" 2>&1; }
if tree fresh && [[ -f $W/fresh/usr/lib/forgede/shell/lib/libapp.so ]]; then
    pass "installs a bundle flutter found unchanged"
else
    fail "a fresh bundle refused: $(tail -2 "$W/tree.log")"
fi
touch -d "2004-01-01" "$T/shell/lib/main.dart"
if ! tree stale && [[ ! -e $W/stale ]] && grep -q "the shell bundle" "$W/tree.log"; then
    pass "refuses a stale bundle, writing nothing"
else
    fail "a stale bundle: $(tail -2 "$W/tree.log")"
fi
exit $failed
