#!/usr/bin/env bash
# install.sh into a throwaway DESTDIR: every file lands, a left-over KWin session
# is removed, an older hand-installed ForgeDE stays complete, and anything
# missing or stale is refused before a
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
for b in hearth-comp hearth-daemon hearthctl hearth-portal forge-fetch forge-livewall; do
    same "$t/$b" "$r/bin/$b" && [[ -x $r/bin/$b ]] || ok=0
done
((ok)) && pass "all 6 binaries, executable" || fail "binaries"

ok=1
for f in "$D"/session/sounds/*.{oga,wav}; do [[ ! -f $f ]] || same "$f" "$r/share/forge/sounds/$(basename "$f")" || ok=0; done
((ok)) && pass "the system sounds" || fail "sounds"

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
same "$D/session/hearth-session" "$r/bin/hearth-session" || ok=0
same "$D/session/hearth.desktop" "$r/share/wayland-sessions/hearth.desktop" || ok=0
same "$D/session/forgede.desktop" "$r/share/wayland-sessions/forgede.desktop" || ok=0
for u in "$D"/session/systemd/*; do same "$u" "$r/lib/systemd/user/$(basename "$u")" || ok=0; done
for app in shell settings; do
    diff -rq "$D/$app/build/linux/x64/release/bundle" "$r/lib/hearth/$app" >/dev/null || ok=0
done
for f in etc/pam.d/forge-lock etc/gamemode.ini usr/bin/forge-gpu-env usr/bin/forge-logout usr/bin/forge-record \
    usr/share/xdg-desktop-portal/portals/forge.portal usr/bin/temper \
    usr/share/wireplumber/wireplumber.conf.d/50-forge-screen-share.conf usr/share/wireplumber/scripts/forge/keep-portal-access.lua; do
    [[ -e $W/root/$f || -L $W/root/$f ]] || { echo "     missing $f"; ok=0; }
done
((ok)) && pass "the Hearth session: its files all there" || fail "session"

# The old command names are links, and the old login entry is a hidden one.
links=(forge-comp:hearth-comp forge-daemon:hearth-daemon forge-portal:hearth-portal forgectl:hearthctl
    forgede-session:hearth-session forge-de-settings:temper)
linked() { # root
    local l ok=1
    for l in "${links[@]}"; do
        [[ -L $1/bin/${l%:*} && $(readlink "$1/bin/${l%:*}") == "${l#*:}" ]] || { echo "     not a link to ${l#*:}: ${l%:*}"; ok=0; }
    done
    grep -qx NoDisplay=true "$1/share/wayland-sessions/forgede.desktop" &&
        grep -qx Exec=hearth-session "$1/share/wayland-sessions/forgede.desktop" || { echo "     forgede.desktop"; ok=0; }
    ((ok))
}
linked "$r" && pass "a fresh install: the old names are links" || fail "old names"
"$D/tools/install.sh" /usr "$W/root" >"$W/install2.log" 2>&1 && linked "$r" &&
    pass "installing again keeps them" || fail "a second install: $(tail -3 "$W/install2.log")"

# Over an older hand-installed ForgeDE: nothing of its own may change.
o=$W/old
keep=(usr/bin/forge-comp usr/bin/forge-daemon usr/bin/forge-portal usr/bin/forgectl usr/bin/forgede-session
    usr/lib/forgede/shell/forge-shell usr/lib/forgede/shell/lib/libapp.so usr/lib/forgede/settings/temper
    usr/share/wayland-sessions/forgede.desktop usr/share/doc/forgede/README.md
    usr/lib/systemd/user/forgede-daemon.service usr/lib/systemd/user/forgede-shell.service
    usr/lib/systemd/user/forgede-polkit.service usr/lib/systemd/user/forgede-wallpaper-login.service
    usr/lib/systemd/user/forgede-session.target)
for f in "${keep[@]}"; do mkdir -p "$o/$(dirname "$f")"; echo "the old desktop's $f" >"$o/$f"; chmod 755 "$o/$f"; done
ln -s /usr/lib/forgede/settings/temper "$o/usr/bin/forge-de-settings"
snapshot() { (cd "$o" && sha256sum "${keep[@]}" && stat -c '%F %a %N' "${keep[@]}" usr/bin/forge-de-settings); }
snapshot >"$W/before"
"$D/tools/install.sh" /usr "$o" >"$W/old.log" 2>&1 || fail "install.sh over the old desktop: $(tail -3 "$W/old.log")"
snapshot >"$W/after"
if diff "$W/before" "$W/after" >"$W/old.diff" && [[ $(find "$o/usr/lib/forgede" -type f | wc -l) == 3 ]] &&
    cmp -s "$D/session/hearth.desktop" "$o/usr/share/wayland-sessions/hearth.desktop" &&
    [[ -x $o/usr/lib/hearth/shell/hearth-shell ]]; then
    pass "over an older ForgeDE: its files are unchanged, Hearth is beside it"
else
    fail "the old desktop changed: $(head -5 "$W/old.diff")"
fi
# The units both desktops share stop with either session.
ok=1
for u in automount clipboard-image clipboard-keep clipboard-text tongs; do
    grep -qx 'PartOf=hearth-session.target forgede-session.target' "$o/usr/lib/systemd/user/forge-$u.service" || ok=0
done
((ok)) && pass "the shared units belong to both sessions" || fail "shared units"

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
cp -p "$t"/hearth-{comp,daemon,portal}{,.d} "$t"/forge-{fetch,livewall}{,.d} "$t"/hearthctl{,.d} "$W/target/release/"
rm "$W/target/release/hearth-comp"
refuses "a missing binary" "$W/target"
cp -p "$t/hearth-comp" "$W/target/release/"
touch -d "2000-01-01" "$W/target/release/hearth-comp"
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
if tree fresh && [[ -f $W/fresh/usr/lib/hearth/shell/lib/libapp.so ]]; then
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
