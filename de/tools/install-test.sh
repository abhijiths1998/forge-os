#!/usr/bin/env bash
# install.sh into a throwaway DESTDIR: every file lands, the old "ForgeDE"
# session is what it was, and anything missing or stale is refused before a
# single file is written. Build first: just build.
#   FORGE_DECORATION_DIR=…/plugins tools/install-test.sh
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
W=${FORGE_NESTED_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/forge-install.XXXXXX")}
t="${CARGO_TARGET_DIR:-$D/target}/release"
deco=org.kde.kdecoration3/org.forgeos.decoration.so
decodir=${FORGE_DECORATION_DIR:-$D/kwin/forge-decoration/build/plugins}
failed=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; }

if FORGE_DECORATION_DIR=$decodir "$D/tools/install.sh" /usr "$W/root" >"$W/install.log" 2>&1; then
    pass "install.sh into a DESTDIR"
else
    fail "install.sh: $(tail -3 "$W/install.log")"
fi
r=$W/root/usr
# installed file = source file
same() { if cmp -s "$1" "$2"; then return 0; else echo "     differs or missing: $2"; return 1; fi; }
ok=1
for b in forge-comp forge-daemon forgectl forge-portal forge-fetch forge-livewall forge-kwin; do
    same "$t/$b" "$r/bin/$b" && [[ -x $r/bin/$b ]] || ok=0
done
((ok)) && pass "all 7 binaries, executable" || fail "binaries"

ok=1
while read -r from to; do
    same "$D/$from" "$W/root/$to" || ok=0
done <<EOF
session/forgede-kwin-session usr/bin/forgede-kwin-session
session/forgede-kwin.desktop usr/share/wayland-sessions/forgede-kwin.desktop
session/kwin/org.forgeos.kwin.desktop usr/share/applications/org.forgeos.kwin.desktop
session/kwin/lockscreen/metadata.json usr/share/plasma/shells/org.forgeos.lockscreen/metadata.json
session/kwin/lockscreen/contents/lockscreen/LockScreen.qml usr/share/plasma/shells/org.forgeos.lockscreen/contents/lockscreen/LockScreen.qml
session/kwin/lockscreen/contents/lockscreen/config.xml usr/share/plasma/shells/org.forgeos.lockscreen/contents/lockscreen/config.xml
../profile/airootfs/usr/local/bin/forge-theme-sync usr/bin/forge-theme-sync
EOF
same "$decodir/$deco" "$r/lib/qt6/plugins/$deco" || ok=0
[[ -x $r/bin/forgede-kwin-session && -x $r/bin/forge-theme-sync ]] || ok=0
((ok)) && pass "the KWin session, its .desktop files, lock theme, title bar plugin, theme sync" || fail "KWin session files"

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
# The old session never starts anything of KWin's.
! grep -qi kwin "$r/bin/forgede-session" "$r/share/wayland-sessions/forgede.desktop" || ok=0
((ok)) && pass "the old ForgeDE session: unchanged, its files all there" || fail "old session"

# Refusals, each on a copy of the build so the real one is never touched.
refuses() { # what, CARGO_TARGET_DIR, decoration dir
    rm -rf "$W/no"
    if CARGO_TARGET_DIR=$2 FORGE_DECORATION_DIR=$3 "$D/tools/install.sh" /usr "$W/no" >"$W/refuse.log" 2>&1; then
        fail "$1: installed anyway"
    elif [[ -e $W/no ]]; then
        fail "$1: refused, but had already written files"
    elif grep -q "missing or older than its sources" "$W/refuse.log"; then
        pass "refuses $1, writing nothing"
    else
        fail "$1: $(tail -2 "$W/refuse.log")"
    fi
}
mkdir -p "$W/target/release" "$W/deco/org.kde.kdecoration3"
cp -p "$t"/forge-{comp,daemon,portal,fetch,livewall,kwin}{,.d} "$t"/forgectl{,.d} "$W/target/release/"
rm "$W/target/release/forge-kwin"
refuses "a missing binary" "$W/target" "$decodir"
cp -p "$t/forge-kwin" "$W/target/release/"
touch -d "2000-01-01" "$W/target/release/forge-kwin"
refuses "a stale binary" "$W/target" "$decodir"
refuses "a missing title bar plugin" "$t/.." "$W/deco"
cp "$decodir/$deco" "$W/deco/$deco"
touch -d "2000-01-01" "$W/deco/$deco"
refuses "a stale title bar plugin" "$t/.." "$W/deco"
exit $failed
