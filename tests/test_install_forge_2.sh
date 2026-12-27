#!/usr/bin/env bash
# Tries utils/install-forge-2.sh on a made-up old machine: a fake HOME, a fake
# system root with a real pacman database, sudo as fakeroot. Needs the build
# (utils/build-forge-2.sh); touches nothing outside de/target/tmp-install.
#   tests/test_install_forge_2.sh
set -euo pipefail
shopt -s nullglob

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${FORGE_2_OUT:-$REPO/de/target/forge-2}"
T="$REPO/de/target/tmp-install"
rm -rf "$T"
mkdir -p "$T"/{stubs,pkgs}

fails=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fails=$((fails + 1)); }
check() { local what=$1; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }

# A stand-in package: name, then PKGBUILD lines for package() and metadata.
mkpkg() { # name, extra PKGBUILD text, package() body
    local d="$T/build/$1"
    mkdir -p "$d"
    cat >"$d/PKGBUILD" <<P
pkgname=$1
pkgver=1.0.0
pkgrel=1
arch=(any)
$2
package() {
    :
    $3
}
P
    (cd "$d" && PKGDEST="$T/pkgs" makepkg --nodeps --force >"$T/build/$1.log" 2>&1) || { cat "$T/build/$1.log"; exit 1; }
}
file() { printf 'install -Dm%s /dev/stdin "$pkgdir%s" <<<"old %s"\n' "${2:-644}" "$1" "$1"; }

# Everything the new packages depend on, as one stand-in, except two so that
# the installer has something to ask pacman for.
deps=$(for f in "$OUT"/pkgs/*.pkg.tar.zst; do bsdtar -xOf "$f" .PKGINFO | sed -n 's/^depend = //p'; done | sort -u |
    grep -vxE 'noto-fonts-emoji|whisper-cpp|hearth|forge-games|firebrand-daemon' | sed 's/[<>=].*//' | tr '\n' ' ')
mkpkg deps-stand-in "provides=($deps)" ""
mkpkg forge-arcade "" "$(file /usr/bin/forge-arcade 755); $(file /usr/lib/forge-arcade/data/a); $(file /usr/share/applications/org.forgeos.arcade.desktop)"
mkpkg forge-browser "" "$(file /usr/bin/forge-browser 755); $(file /usr/share/applications/org.forgeos.browser.desktop)"
mkpkg meniscus "" "$(file /usr/bin/meniscus 755); install -d \"\$pkgdir/usr/bin\"; ln -s meniscus \"\$pkgdir/usr/bin/forge-terminal\""
mkpkg forge-games "" "$(file /usr/bin/hardlight 755)"

cat >"$T/pacman.conf" <<C
[options]
Architecture = auto
SigLevel = Never
LocalFileSigLevel = Never
C
# pacman with a config of its own; -S (there is no network here) installs a
# stand-in for each asked package.
cat >"$T/stubs/pacman" <<S
#!/usr/bin/env bash
args=() names=() sync=0 up=0 dbargs=()
for a in "\$@"; do [[ \$a == -S ]] && sync=1; [[ \$a == -U ]] && up=1; done
echo "pacman \$*" >>"$T/calls"
if ((sync)); then
    while ((\$#)); do
        case \$1 in
            --root | --dbpath | --logfile | --cachedir) dbargs+=("\$1" "\$2"); shift 2 ;;
            -S | --needed) shift ;;
            *) names+=("\$1"); shift ;;
        esac
    done
    [[ -z \${DECLINE:-} ]] || exit 1
    for n in "\${names[@]}"; do
        d="$T/build/sync-\$n"; mkdir -p "\$d"
        printf 'pkgname=%s\npkgver=1\npkgrel=1\narch=(any)\npackage() { :; }\n' "\$n" >"\$d/PKGBUILD"
        (cd "\$d" && env -u LD_PRELOAD -u FAKEROOTKEY PKGDEST="\$d" makepkg --nodeps --force >log 2>&1) || exit 1
        /usr/bin/pacman --config "$T/pacman.conf" "\${dbargs[@]}" --noconfirm -U "\$d"/*.pkg.tar.zst >/dev/null || exit 1
    done
    exit 0
fi
if ((up)) && [[ \${FAIL_U:-} == before ]]; then exit 1; fi
/usr/bin/pacman --config "$T/pacman.conf" "\$@" || exit
if ((up)) && [[ \${FAIL_U:-} == after ]]; then exit 1; fi
S
printf '#!/usr/bin/env bash\necho "sudo $*" >>%q\n# fakeroot cannot fake the chown tar makes here.\n[[ $1 == tar ]] && set -- "$@" --no-same-owner\nexec fakeroot -- "$@"\n' "$T/calls" >"$T/stubs/sudo"
printf '#!/usr/bin/env bash\necho "systemctl $*" >>%q\n' "$T/calls" >"$T/stubs/systemctl"
chmod +x "$T"/stubs/*

R="$T/root" H="$T/home"
put() { # path, mode, content
    mkdir -p "$(dirname "$1")"
    printf '%s\n' "$3" >"$1"
    chmod "$2" "$1"
}
old_machine() {
    chmod -R u+w "$R" "$H" 2>/dev/null || true
    rm -rf "$R" "$H"
    mkdir -p "$R"/var/{lib/pacman,log,cache/pacman/pkg}
    fakeroot -- /usr/bin/pacman --config "$T/pacman.conf" --root "$R" --dbpath "$R/var/lib/pacman" \
        --logfile "$R/var/log/pacman.log" --noconfirm -U "$T"/pkgs/*.pkg.tar.zst >/dev/null
    local f
    # The hand-installed ForgeDE.
    for f in forge-comp forge-daemon forge-portal forgectl forgede-session forge-fetch forge-theme-sync forge-logout; do
        put "$R/usr/bin/$f" 755 "old $f"
    done
    put "$R/usr/lib/forgede/shell/forge-shell" 755 "old shell"
    put "$R/usr/lib/forgede/settings/forge-de-settings" 755 "old settings"
    ln -s /usr/lib/forgede/settings/forge-de-settings "$R/usr/bin/forge-de-settings"
    put "$R/usr/share/wayland-sessions/forgede.desktop" 644 $'[Desktop Entry]\nName=ForgeDE\nExec=forgede-session'
    put "$R/usr/lib/systemd/user/forgede-shell.service" 644 "old unit"
    put "$R/usr/lib/systemd/user/forge-clipboard-text.service" 644 "old shared unit"
    put "$R/etc/pam.d/forge-lock" 644 "old pam"
    put "$R/etc/gamemode.ini" 644 "old gamemode"
    put "$R/usr/share/applications/org.forgeos.desktopsettings.desktop" 644 "old settings entry"
    # An icon no package owns, where a new package wants its own.
    put "$R/usr/share/icons/hicolor/scalable/apps/org.forgeos.quench.svg" 644 "stray icon"

    # Developer installs in the home, and data that must survive.
    local a apps="$H/.local/share/applications"
    for a in forge-calendar forge-files forge-gaming forge-launcher forge-notes forge-shot forge-store forge-themes forge-thermal forge-control; do
        put "$H/.local/lib/$a/$a" 755 "dev $a"
        put "$H/.local/lib/$a/data/x" 644 data
    done
    put "$H/.local/lib/forge-notes/forge-notes-rec" 755 "dev rec"
    mkdir -p "$H/.local/bin" "$apps" "$H/.config/autostart" "$H/.config/systemd/user/graphical-session.target.wants"
    for a in forge-calendar forge-files forge-gaming forge-launcher forge-notes forge-shot forge-store forge-themes forge-control; do
        ln -s "$H/.local/lib/$a/$a" "$H/.local/bin/$a"
    done
    ln -s "$H/.local/lib/forge-notes/forge-notes-rec" "$H/.local/bin/forge-notes-rec"
    ln -s "$H/.local/lib/forge-themes/forge-themes" "$H/.local/bin/forge-themekit"
    ln -s "$H/.local/lib/forge-thermal/forge-thermal" "$H/.local/bin/forge-thermal-app"
    ln -s "$H/Projects/x/apps/forge-gamed/build/forge-gamed" "$H/.local/bin/forge-gamed"
    put "$H/.local/bin/forge-record" 755 "os tool, not ours to remove"
    for a in calendar calendar-autostart files gaming launcher launcher-autostart notes shot store themes wallpapers thermal control; do
        put "$apps/org.forgeos.$a.desktop" 644 $'[Desktop Entry]\nExec='"$H/.local/lib/forge-$a/x"
    done
    put "$apps/org.forgeos.themekit.desktop" 644 $'[Desktop Entry]\nExec='"$H/.local/bin/forge-themekit"
    put "$apps/mimeinfo.cache" 644 "[MIME Cache]"
    put "$H/.config/autostart/org.forgeos.launcher-autostart.desktop" 644 $'[Desktop Entry]\nExec='"$H/.local/bin/forge-launcher --background"
    put "$H/.config/autostart/org.forgeos.control-autostart.desktop" 644 $'[Desktop Entry]\nExec='"$H/.local/bin/forge-control --background"
    put "$H/.config/systemd/user/forge-gamed.service" 644 $'[Service]\nExecStart='"$H/.local/bin/forge-gamed"
    ln -s ../forge-gamed.service "$H/.config/systemd/user/graphical-session.target.wants/forge-gamed.service"
    put "$H/.local/share/forge-notes/models/m.bin" 644 model
    put "$H/.local/share/forge-gaming/library.json" 644 '{}'
    put "$H/.local/share/forgeos/forge-browser/Cookies" 600 cookies
    put "$H/.config/forge/forge.toml" 644 'files = "forge-files"'
    put "$H/Documents/Forge Notes/a.md" 644 note
}

# Everything in the fake machine: type, mode, link target, contents. The
# pacman log and the backups are records, not state.
snapshot() {
    (cd "$T" && find root home \( -path root/var/log -o -path root/var/cache -o -path home/forge-2-backups \) -prune -o -print0 |
        sort -z | while IFS= read -r -d '' p; do
            if [[ -L $p ]]; then echo "l $p $(readlink "$p")"
            elif [[ -d $p ]]; then echo "d $(stat -c %a "$p") $p"
            elif [[ -n ${NO_DATES:-} && $p == root/var/lib/pacman/local/*/desc ]]; then
                echo "f $(stat -c %a "$p") $p $(sed '/%INSTALLDATE%/,+1d' "$p" | sha256sum)"
            else echo "f $(stat -c %a "$p") $p $(sha256sum <"$p")"; fi
        done)
}

install() { # answers, args...
    local answers=$1; shift
    printf '%s\n' "$answers" | env HOME="$H" FORGE_ROOT="$R" FORGE_2_OUT="$OUT" PATH="$T/stubs:$PATH" \
        XDG_CONFIG_HOME="$H/.config" XDG_DATA_HOME="$H/.local/share" "$REPO/utils/install-forge-2.sh" "$@"
}
same() { snapshot >"$T/now"; if diff "$1" "$T/now" >"$T/diff"; then return 0; else head -30 "$T/diff"; return 1; fi; }
has() { [[ -e "$1" || -L "$1" ]]; }
no() { ! has "$1"; }
linkto() { [[ $(readlink "$1") == "$2" ]]; }
content() { [[ $(cat "$1") == "$2" ]]; }

echo "== dry run changes nothing"
old_machine
snapshot >"$T/before"
: >"$T/calls"
install "" --dry-run >"$T/dry.txt" 2>&1 || { cat "$T/dry.txt"; bad "dry run runs"; }
check "nothing changed" same "$T/before"
check "no sudo, no pacman -U or -S" bash -c '! grep -E "^sudo|-U|-S " "$1"' _ "$T/calls"
check "no backup made" no "$H/forge-2-backups"

echo "== saying no changes nothing"
install "n" >"$T/no.txt" 2>&1 || true
check "nothing changed" same "$T/before"

echo "== declining the needed packages changes nothing"
DECLINE=1 install "y" >"$T/decline.txt" 2>&1 && bad "it should stop" || ok "stops"
check "nothing changed" same "$T/before"

echo "== install"
install "y" >"$T/install.txt" 2>&1 || { tail -30 "$T/install.txt"; bad "install runs"; }
for f in forge-comp forge-daemon forge-portal forgectl forgede-session; do
    check "old $f kept" content "$R/usr/bin/$f" "old $f"
done
check "old shell kept" content "$R/usr/lib/forgede/shell/forge-shell" "old shell"
check "old settings link kept" linkto "$R/usr/bin/forge-de-settings" /usr/lib/forgede/settings/forge-de-settings
check "old login entry kept" grep -qx Exec=forgede-session "$R/usr/share/wayland-sessions/forgede.desktop"
check "old unit kept" content "$R/usr/lib/systemd/user/forgede-shell.service" "old unit"
check "Hearth login entry" has "$R/usr/share/wayland-sessions/hearth.desktop"
for f in hearth-comp hearth-daemon hearthctl hearth-portal hearth-session temper prospector ingot etch etch-rec daymark bloomery \
    firebrand firebrand-daemon cinder hallmark patina quench firesteel firstheat meniscus tongs bellows striker diecast weld smelter; do
    check "command $f" has "$R/usr/bin/$f"
done
for f in forge-files forge-browser forge-notes forge-notes-rec forge-calendar forge-store forge-gaming forge-gamed forge-arcade \
    forge-shot forge-themes forge-themekit forge-thermal-app forge-launcher forge-welcome forge-terminal; do
    check "old command $f is a link" test -L "$R/usr/bin/$f"
done
check "smelter's root helper 755" test "$(stat -c %a "$R/usr/lib/smelter/smelter-root")" = 755
check "smelter's polkit action 644" test "$(stat -c %a "$R/usr/share/polkit-1/actions/org.forgeos.smelter.policy")" = 644
check "replaced packages gone" bash -c '! /usr/bin/pacman --config "$1" --root "$2" --dbpath "$2/var/lib/pacman" -Qq | grep -xE "forge-arcade|forge-browser"' _ "$T/pacman.conf" "$R"
for f in forge-calendar forge-files forge-gaming forge-launcher forge-notes forge-shot forge-store forge-themes forge-thermal; do
    check "dev bundle $f removed" no "$H/.local/lib/$f"
    check "dev command $f removed" no "$H/.local/bin/$f"
done
for f in forge-notes-rec forge-themekit forge-thermal-app forge-gamed; do check "dev command $f removed" no "$H/.local/bin/$f"; done
for f in calendar calendar-autostart files gaming launcher launcher-autostart notes shot store themes themekit wallpapers thermal; do
    check "dev entry $f removed" no "$H/.local/share/applications/org.forgeos.$f.desktop"
done
check "old autostart removed" no "$H/.config/autostart/org.forgeos.launcher-autostart.desktop"
check "new game daemon enabled" has "$H/.config/systemd/user/graphical-session.target.wants/firebrand-daemon.service"
check "old daemon unit removed" no "$H/.config/systemd/user/forge-gamed.service"
check "control center left" has "$H/.local/lib/forge-control/forge-control"
check "control autostart left" has "$H/.config/autostart/org.forgeos.control-autostart.desktop"
check "forge-record left" has "$H/.local/bin/forge-record"
check "models kept" has "$H/.local/share/forge-notes/models/m.bin"
check "game library kept" has "$H/.local/share/forge-gaming/library.json"
check "browser profile kept" has "$H/.local/share/forgeos/forge-browser/Cookies"
check "notes kept" has "$H/Documents/Forge Notes/a.md"
check "a backup" test -f "$(echo "$H"/forge-2-backups/*/complete)"
NO_DATES=1 snapshot >"$T/installed"
first=$(sha256sum "$H"/forge-2-backups/*/{system,home}.tar)

echo "== second install"
sleep 1
install "y" >"$T/install2.txt" 2>&1 || { tail -30 "$T/install2.txt"; bad "second install runs"; }
check "a second backup" test "$(ls "$H/forge-2-backups" | wc -l)" = 2
check "the first backup untouched" sha256sum --quiet -c <<<"$first"
# A reinstall rewrites only the install date in pacman's records.
NO_DATES=1 check "same machine after it" same "$T/installed"

echo "== undo"
# Hearth's first login adds shortcuts to the settings both desktops share.
echo '"Super+V" = "spawn tongs"' >>"$H/.config/forge/forge.toml"
install $'y\ny' --undo >"$T/undo.txt" 2>&1 || { tail -30 "$T/undo.txt"; bad "undo runs"; }
check "everything as before" same "$T/before"
cp "$T/diff" "$T/diff-undo"

for when in before after; do
    echo "== pacman fails ($when installing), then undo"
    old_machine
    snapshot >"$T/before"
    FAIL_U=$when install "y" >"$T/fail-$when.txt" 2>&1 && bad "it should fail" || ok "stops with an error"
    check "says how to undo" grep -q -- --undo "$T/fail-$when.txt"
    check "developer installs still there" has "$H/.local/lib/forge-files/forge-files"
    install "y" --undo >"$T/undo-$when.txt" 2>&1 || { tail -30 "$T/undo-$when.txt"; bad "undo runs"; }
    check "everything as before" same "$T/before"
done

echo "== undo, keeping the settings made since"
old_machine
install "y" >"$T/install3.txt" 2>&1 || { tail -30 "$T/install3.txt"; bad "install runs"; }
echo "# since" >>"$H/.config/forge/forge.toml"
install $'y\nn' --undo >"$T/undo3.txt" 2>&1 || { tail -30 "$T/undo3.txt"; bad "undo runs"; }
check "settings kept" grep -qx "# since" "$H/.config/forge/forge.toml"
check "says where the earlier ones are" grep -q settings.tar "$T/undo3.txt"

echo
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
