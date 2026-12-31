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
# the installer has something to ask pacman for. Never one of the packages
# themselves: pacman -Q would take the stand-in for it.
own=$(for f in "$OUT"/pkgs/*.pkg.tar.zst; do bsdtar -xOqf "$f" .PKGINFO | sed -n 's/^pkgname = //p'; done)
deps=$(for f in "$OUT"/pkgs/*.pkg.tar.zst; do bsdtar -xOqf "$f" .PKGINFO | sed -n 's/^depend = //p'; done | sort -u |
    sed 's/[<>].*//' | grep -vxF -e "$own" -e noto-fonts-emoji -e whisper-cpp -e neovim -e emacs-wayland | tr '\n' ' ')
mkpkg deps-stand-in "provides=($deps)" ""
mkpkg forge-arcade "" "$(file /usr/bin/forge-arcade 755); $(file /usr/lib/forge-arcade/data/a); $(file /usr/share/applications/org.forgeos.arcade.desktop)"
mkpkg forge-browser "" "$(file /usr/bin/forge-browser 755); $(file /usr/share/applications/org.forgeos.browser.desktop)"
mkpkg meniscus "" "$(file /usr/bin/meniscus 755); $(file /usr/share/applications/org.forgeos.meniscus.desktop); install -d \"\$pkgdir/usr/bin\"; ln -s meniscus \"\$pkgdir/usr/bin/forge-terminal\""
mkpkg forge-games "" "$(file /usr/bin/hardlight 755)"
# An editor under its old name: only --with-editors replaces it.
mkpkg forge-emacs "" "$(file /usr/bin/forge-emacs 755); $(file /usr/share/applications/org.forgeos.emacs.desktop)"
editors=("$OUT"/pkgs/{smithy,drophammer}-*.pkg.tar.zst)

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
cat >"$T/stubs/sudo" <<S
#!/usr/bin/env bash
echo "sudo \$*" >>"$T/calls"
[[ -z \${FAIL_TAR:-} || \$1 != tar || \$2 != -cpf ]] || { echo "tar: No space left on device" >&2; exit 2; }
[[ -z \${FAIL_UNTAR:-} || \$1 != tar || \$2 != -xpf ]] || exit 2
# fakeroot cannot fake the chown tar makes here.
[[ \$1 == tar ]] && set -- "\$@" --no-same-owner
if [[ -n \${FAIL_DESKTOP:-} && \$1 == */tools/install.sh ]]; then fakeroot -- "\$@"; exit 1; fi
exec fakeroot -- "\$@"
S
printf '#!/usr/bin/env bash\n[[ -n ${DF_FULL:-} ]] && { echo Avail; echo 1000; exit 0; }\nexec /usr/bin/df "$@"\n' >"$T/stubs/df"
printf '#!/usr/bin/env bash\necho "systemctl $*" >>%q\n' "$T/calls" >"$T/stubs/systemctl"
chmod +x "$T"/stubs/*

# Spaces in both, as a home folder may have.
R="$T/the root" H="$T/old home"
put() { # path, mode, content
    mkdir -p "$(dirname "$1")"
    printf '%s\n' "$3" >"$1"
    chmod "$2" "$1"
}
old_machine() {
    chmod -R u+w "$R" "$H" 2>/dev/null || true
    rm -rf "$R" "$H"
    mkdir -p "$R"/var/{lib/pacman,log,cache/pacman/pkg}
    # pacman makes one for a package's scriptlet; a real machine has it already.
    mkdir -m 1777 "$R/tmp"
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
    # Its portal setup, under the names Hearth uses too.
    put "$R/usr/share/xdg-desktop-portal/forge-portals.conf" 644 "old portals.conf"
    put "$R/usr/share/xdg-desktop-portal/portals/forge.portal" 644 "old forge.portal"
    put "$R/usr/share/dbus-1/services/org.freedesktop.impl.portal.desktop.forge.service" 644 "old portal service"
    # Permission choices made earlier: the user's, whatever happens.
    put "$H/.local/state/touchstone/permissions.json" 600 '{}'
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
    put "$H/.local/share/forge-emacs/history" 644 'emacs history'
    put "$H/.local/share/forge-code/shada" 644 'nvim history'
    put "$H/.local/share/forgeos/forge-browser/Cookies" 600 cookies
    put "$H/.config/forge/forge.toml" 644 '[panel]
pinned = ["org.forgeos.meniscus", "org.forgeos.files", "org.forgeos.gaming"]

[dock]
pinned = [
    "org.forgeos.files",
    "org.forgeos.meniscus",
    "org.forgeos.browser.desktop",
    "org.forgeos.notes",
    "org.forgeos.store",
    "org.forgeos.desktopsettings",
    "org.forgeos.emacs",
]

[default_apps]
files = "forge-files"

[[window_rules]]
app_id = "org.forgeos.notes*"'
    # An older theme sync that wins over any in /usr/bin, a regular file where
    # Hearth has a link, and what an earlier KWin session left behind.
    put "$R/usr/local/bin/forge-theme-sync" 755 "older theme sync"
    put "$R/usr/share/icons/hicolor/48x48/apps/org.forgeos.desktopsettings.png" 644 "old icon"
    put "$R/usr/share/wayland-sessions/forgede-kwin.desktop" 644 "old kwin"
    put "$R/usr/share/doc/hearth/adr/0000-old.md" 644 "old adr"
    put "$H/Documents/Forge Notes/a.md" 644 note
}

# Everything in the fake machine: type, mode, link target, contents. The
# pacman log and the backups are records, not state. With NO_DATES, pacman's
# install dates are left out too.
snapshot() {
    (
        cd "$T"
        skip=(\( -path "the root/var/log" -o -path "the root/var/cache" -o -path "old home/forge-2-backups" \) -prune -o)
        desc="the root/var/lib/pacman/local/*/desc"
        [[ -n ${NO_DATES:-} ]] || desc=""
        find "the root" "old home" "${skip[@]}" \( -type l -printf 'l %p %l\n' -o -type d -printf 'd %m %p\n' -o -printf 'f %m %p\n' \) | sort
        find "the root" "old home" "${skip[@]}" -type f ! -path "$desc" -print0 | sort -z | xargs -0 -r sha256sum
        [[ -z $desc ]] || find "the root/var/lib/pacman/local" -name desc -print0 | sort -z |
            while IFS= read -r -d '' p; do echo "$p $(sed '/%INSTALLDATE%/,+1d' "$p" | sha256sum)"; done
    )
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
# The pins of one forge.toml table, one a line.
pins() { sed -n "/^\[$1\]/,/^\[/p" "$H/.config/forge/forge.toml" | sed -n "/pinned/,/\]/p" | grep -o "\"[^\"]*\"" | tr -d \"; }
# As the desktop before the rename finds a pin: the first entry of that name,
# and only if it is not hidden.
resolves() {
    local id=${1%.desktop} f
    for f in "$H/.local/share/applications/$id.desktop" "$R/usr/share/applications/$id.desktop"; do
        [[ -f $f ]] || continue
        ! grep -qx -e NoDisplay=true -e Hidden=true "$f"
        return
    done
    return 1
}
all_resolve() {
    local t p n=0 bad=0
    for t in panel dock; do
        while read -r p; do
            n=$((n + 1))
            resolves "$p" || { echo "    no menu entry for the pin $p"; bad=1; }
        done < <(pins "$t")
    done
    ((n > 0 && bad == 0))
}

echo "== dry run changes nothing"
old_machine
check "the old machine's pins all resolve" all_resolve
snapshot >"$T/before"
: >"$T/calls"
install "" --dry-run >"$T/dry.txt" 2>&1 || { cat "$T/dry.txt"; bad "dry run runs"; }
check "nothing changed" same "$T/before"
check "no sudo, no pacman -U or -S" bash -c '! grep -E "^sudo|-U|-S " "$1"' _ "$T/calls"
check "no backup made" no "$H/forge-2-backups"
check "dry run lists the pins" grep -q "org.forgeos.notes -> org.forgeos.etch" "$T/dry.txt"
check "dry run lists the theme sync" grep -q "link to /usr/bin/forge-theme-sync" "$T/dry.txt"
for w in /usr/bin/touchstone /usr/lib/systemd/user/touchstone.service xdg-desktop-portal.service.d/50-hearth.conf \
    /usr/lib/hearth/xdg/ "app permissions (~/.local/state/touchstone)"; do
    check "dry run lists $w" grep -qF "$w" "$T/dry.txt"
done
check "dry run mentions --with-editors" grep -q -- --with-editors "$T/dry.txt"
check "dry run leaves the editors out" bash -c '! grep -E "smithy|drophammer|neovim" "$1" | grep -v -- --with-editors' _ "$T/dry.txt"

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
check "old portals.conf kept" content "$R/usr/share/xdg-desktop-portal/forge-portals.conf" "old portals.conf"
check "Hearth's own portals.conf" grep -q "ScreenCast=forge" "$R/usr/lib/hearth/xdg/xdg-desktop-portal/forge-portals.conf"
check "the portal's name starts the session helper" grep -qx "Exec=/usr/bin/hearth-session portal-backend" \
    "$R/usr/share/dbus-1/services/org.freedesktop.impl.portal.desktop.forge.service"
check "portal drop-in" has "$R/usr/lib/systemd/user/xdg-desktop-portal.service.d/50-hearth.conf"
# Hearth streams shares itself: nothing sets up xdg-desktop-portal-wlr.
check "no streamer drop-in" test ! -e "$R/usr/lib/systemd/user/xdg-desktop-portal-wlr.service.d/50-hearth.conf"
check "no streamer chooser" test ! -e "$R/usr/lib/hearth/xdg/xdg-desktop-portal-wlr/config"
check "no system-wide streamer config" test ! -e "$R/etc/xdg/xdg-desktop-portal-wlr"
check "broker unit" has "$R/usr/lib/systemd/user/touchstone.service"
check "the session wants the broker" grep -q "Wants=.*touchstone.service" "$R/usr/lib/systemd/user/hearth-session.target"
check "nothing enables the broker" bash -c '! find "$1/usr/lib/systemd/user" -path "*.wants/touchstone.service" | grep -q .' _ "$R"
# The broker trusts callers by /proc/PID/exe: each path must be the program
# itself, not a link or a script.
for p in $(grep -oP '\("\K/usr/[^"]+(?=",\s*Role::)' "$REPO/de/crates/touchstone/src/server.rs") /usr/bin/touchstone; do
    check "a program at $p" bash -c '[[ -f $1 && ! -L $1 && $(head -c4 "$1") == $'"'"'\x7fELF'"'"' ]]' _ "$R$p"
done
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
check "a backup" compgen -G "$H/forge-2-backups/*/complete"
check "no editor installed unasked" no "$R/usr/bin/smithy"
check "the old editor left" content "$R/usr/bin/forge-emacs" "old /usr/bin/forge-emacs"
check "neither Neovim nor Emacs asked for" bash -c '! grep -E "neovim|emacs-wayland" "$1"' _ "$T/calls"
check "old theme sync is a link to the new" linkto "$R/usr/local/bin/forge-theme-sync" /usr/bin/forge-theme-sync
check "the new theme sync is there" has "$R/usr/bin/forge-theme-sync"
check "every pin still has a menu entry" all_resolve
check "dock pins renamed" test "$(pins dock | tr "\n" " ")" = "org.forgeos.ingot org.forgeos.meniscus org.forgeos.prospector.desktop org.forgeos.etch org.forgeos.bloomery org.forgeos.desktopsettings org.forgeos.emacs "
check "panel pins renamed" test "$(pins panel | tr "\n" " ")" = "org.forgeos.meniscus org.forgeos.ingot org.forgeos.firebrand "
check "window rule renamed" grep -qxF "app_id = \"org.forgeos.etch*\"" "$H/.config/forge/forge.toml"
check "commands in forge.toml left" grep -qx "files = \"forge-files\"" "$H/.config/forge/forge.toml"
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
check "undo says the permissions are kept" grep -q "local/state/touchstone" "$T/undo.txt"
cp "$T/diff" "$T/diff-undo"

for when in before after; do
    echo "== pacman fails ($when installing), then undo"
    old_machine
    snapshot >"$T/before"
    FAIL_U=$when install "y" >"$T/fail-$when.txt" 2>&1 && bad "it should fail" || ok "stops with an error"
    check "says how to undo" grep -q -- --undo "$T/fail-$when.txt"
    check "developer installs still there" has "$H/.local/lib/forge-files/forge-files"
    check "the old desktop's pins all resolve" all_resolve
    install "y" --undo >"$T/undo-$when.txt" 2>&1 || { tail -30 "$T/undo-$when.txt"; bad "undo runs"; }
    check "everything as before" same "$T/before"
done

echo "== undo, keeping the settings made since"
old_machine
install "y" >"$T/install3.txt" 2>&1 || { tail -30 "$T/install3.txt"; bad "install runs"; }
echo "# since" >>"$H/.config/forge/forge.toml"
install $'y\nn' --undo >"$T/undo3.txt" 2>&1 || { tail -30 "$T/undo3.txt"; bad "undo runs"; }
check "settings kept" grep -qx "# since" "$H/.config/forge/forge.toml"
check "kept settings name the old apps again" all_resolve
check "no new id left in them" bash -c '! grep -E "org\.forgeos\.(ingot|etch|prospector|bloomery|firebrand)" "$1"' _ "$H/.config/forge/forge.toml"
check "says where the earlier ones are" grep -q settings.tar "$T/undo3.txt"

echo "== undo straight after: no question about the settings"
old_machine
snapshot >"$T/before"
install "y" >"$T/install4.txt" 2>&1 || { tail -30 "$T/install4.txt"; bad "install runs"; }
install "y" --undo >"$T/undo4.txt" 2>&1 || { tail -30 "$T/undo4.txt"; bad "undo runs"; }
check "everything as before" same "$T/before"
check "nothing asked about settings" bash -c '! grep -q "have changed" "$1"' _ "$T/undo4.txt"
install "y" --undo >"$T/undo5.txt" 2>&1 && bad "a second undo should say there is none" || ok "a second undo says so"
check "and changes nothing" same "$T/before"

echo "== undo after Hearth has saved its pins"
old_machine
install "y" >"$T/install5.txt" 2>&1 || { tail -30 "$T/install5.txt"; bad "install runs"; }
sed -i 's/org\.forgeos\.desktopsettings/org.forgeos.temper/' "$H/.config/forge/forge.toml"
install $'y\nn' --undo >"$T/undo6.txt" 2>&1 || { tail -30 "$T/undo6.txt"; bad "undo runs"; }
check "every pin resolves, Temper's too" all_resolve

echo "== no room on the disk"
old_machine
snapshot >"$T/before"
: >"$T/calls"
DF_FULL=1 install "y" >"$T/full.txt" 2>&1 && bad "it should stop" || ok "stops"
check "says so" grep -q "not enough room" "$T/full.txt"
check "nothing changed" same "$T/before"
check "no sudo" bash -c '! grep -q ^sudo "$1"' _ "$T/calls"

echo "== the disk fills during the backup"
old_machine
FAIL_TAR=1 install "y" >"$T/tar.txt" 2>&1 && bad "it should stop" || ok "stops"
check "says the backup failed" grep -q "backup failed" "$T/tar.txt"
check "no half backup left" bash -c '! compgen -G "$1/forge-2-backups/*"' _ "$H"
check "Hearth not installed" no "$R/usr/bin/hearth-comp"
check "theme sync untouched" content "$R/usr/local/bin/forge-theme-sync" "older theme sync"
check "developer installs there" has "$H/.local/lib/forge-files/forge-files"

echo "== pacman busy"
old_machine
: >"$R/var/lib/pacman/db.lck"
snapshot >"$T/before"
install "y" >"$T/lock.txt" 2>&1 && bad "it should stop" || ok "stops"
check "nothing changed" same "$T/before"

echo "== the desktop step fails halfway, run again, then undo"
old_machine
snapshot >"$T/before"
FAIL_DESKTOP=1 install "y" >"$T/half.txt" 2>&1 && bad "it should fail" || ok "stops with an error"
check "says how to undo" grep -q -- --undo "$T/half.txt"
sleep 1
install "y" >"$T/half2.txt" 2>&1 || { tail -30 "$T/half2.txt"; bad "a second run finishes"; }
check "pins renamed by the second run" grep -q org.forgeos.etch "$H/.config/forge/forge.toml"
install "y" --undo >"$T/undo7.txt" 2>&1 || { tail -30 "$T/undo7.txt"; bad "undo runs"; }
check "everything as before" same "$T/before"

echo "== an undo that stops halfway can be run again"
old_machine
snapshot >"$T/before"
install "y" >"$T/install8.txt" 2>&1 || { tail -30 "$T/install8.txt"; bad "install runs"; }
FAIL_UNTAR=1 install "y" --undo >"$T/undo8.txt" 2>&1 && bad "it should fail" || ok "stops with an error"
check "says to run it again" grep -q "run it again" "$T/undo8.txt"
install "y" --undo >"$T/undo9.txt" 2>&1 || { tail -30 "$T/undo9.txt"; bad "the second undo runs"; }
check "everything as before" same "$T/before"

if ((${#editors[@]} == 2)); then
    echo "== the editors, asked for"
    old_machine
    snapshot >"$T/before"
    install "" --with-editors --dry-run >"$T/dry-e.txt" 2>&1 || { tail -30 "$T/dry-e.txt"; bad "dry run runs"; }
    check "nothing changed" same "$T/before"
    for w in smithy drophammer neovim emacs-wayland "org.forgeos.emacs -> org.forgeos.drophammer"; do
        check "the plan has $w" grep -q -- "$w" "$T/dry-e.txt"
    done
    install "y" --undo --with-editors >"$T/bad-e.txt" 2>&1 && bad "--undo --with-editors should stop" || ok "--undo goes alone"
    install "y" --with-editors >"$T/install-e.txt" 2>&1 || { tail -30 "$T/install-e.txt"; bad "install runs"; }
    for f in smithy drophammer; do check "command $f" has "$R/usr/bin/$f"; done
    for f in forge-code forge-emacs; do check "old command $f is a link" test -L "$R/usr/bin/$f"; done
    check "Neovim and Emacs brought in" /usr/bin/pacman --config "$T/pacman.conf" --root "$R" --dbpath "$R/var/lib/pacman" -Qq neovim emacs-wayland
    check "Smithy's config is there" has "$R/usr/share/forge/nvim/init.lua"
    check "Drophammer's config is there" has "$R/usr/share/forge/emacs/init.el"
    check "its pin renamed" grep -q '"org.forgeos.drophammer"' "$H/.config/forge/forge.toml"
    check "every pin still has a menu entry" all_resolve
    check "Forge Emacs data left" content "$H/.local/share/forge-emacs/history" "emacs history"
    check "Forge Code data left" content "$H/.local/share/forge-code/shada" "nvim history"
    install "y" --undo >"$T/undo-e.txt" 2>&1 || { tail -30 "$T/undo-e.txt"; bad "undo runs"; }
    check "everything as before" same "$T/before"
else
    echo "== the editors: not built (utils/build-forge-2.sh --with-editors), not tried"
    old_machine
    install "y" --with-editors >"$T/no-e.txt" 2>&1 && bad "it should stop" || ok "stops"
    check "says how to build them" grep -q "utils/build-forge-2.sh smithy drophammer" "$T/no-e.txt"
fi

echo
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
