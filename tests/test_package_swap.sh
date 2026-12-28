#!/usr/bin/env bash
# Looks inside the built packages (utils/build-forge-2.sh) and lets pacman
# swap stand-ins of the old names for them, in a throwaway root (fakeroot; no
# root needed, nothing outside de/target/tmp-swap).
#   tests/test_package_swap.sh
set -euo pipefail
shopt -s nullglob

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${FORGE_2_OUT:-$REPO/de/target/forge-2}"
T="$REPO/de/target/tmp-swap"
rm -rf "$T"
mkdir -p "$T"/{old,repo,build,root/var/lib/pacman,root/var/log}
R="$T/root"

fails=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fails=$((fails + 1)); }

printf '[options]\nArchitecture = auto\nSigLevel = Never\nLocalFileSigLevel = Never\n' >"$T/pacman.conf"
pm() {
    fakeroot -- pacman --config "$T/pacman.conf" --root "$R" --dbpath "$R/var/lib/pacman" \
        --logfile "$R/var/log/pacman.log" --noconfirm "$@"
}

echo "== contents"
new=("$OUT"/pkgs/*.pkg.tar.zst)
declare -A owner=()
for f in "${new[@]}"; do
    info=$(bsdtar -xOf "$f" .PKGINFO)
    n=$(sed -n 's/^pkgname = //p' <<<"$info")
    files=$(bsdtar -tf "$f" | grep -v -e '^\.' -e '/$' || true)
    echo "  $n: $(wc -l <<<"$files") files, links: $(bsdtar -tvf "$f" | grep '^l' | sed 's/.* \([^ ]* -> .*\)/\1/' | grep -v '\.so' | tr '\n' ';')"
    bsdtar -tf "$f" | grep -qx .INSTALL && echo "    has .INSTALL"
    while read -r p; do
        [[ -z ${owner[$p]:-} ]] || bad "$p is in $n and ${owner[$p]}"
        owner[$p]=$n
    done <<<"$files"
    bsdtar -tvf "$f" | awk '$1 ~ /^-..[sS]|^-.....[sS]|^-.......w/' | grep . && bad "$n: setuid, setgid or world-writable"
done
ok "${#new[@]} packages, ${#owner[@]} files"

echo "== swap"
mk() { # name, package() body
    local d="$T/build/$1"
    mkdir -p "$d"
    printf 'pkgname=%s\npkgver=9.0\npkgrel=1\narch=(any)\n%s\npackage() {\n    :\n    %s\n}\n' "$1" "${3:-}" "$2" >"$d/PKGBUILD"
    (cd "$d" && PKGDEST="$T/old" makepkg --nodeps --force >log 2>&1) || { cat "$d/log"; exit 1; }
}
old=(forge-store forge-browser forge-files forge-notes forge-calendar forge-gaming forge-gamed forge-arcade forge-shot
    forge-themes forge-thermal forge-launcher forge-welcome forge-code forge-emacs forge-terminal forgede)
# An old name only takes part where the package that replaces it was built.
have=" $(for f in "${new[@]}"; do bsdtar -xOf "$f" .PKGINFO | sed -n 's/^\(pkgname\|replaces\) = //p'; done | tr '\n' ' ') "
kept=()
for n in "${old[@]}"; do
    if [[ $have == *" $n "* ]]; then kept+=("$n"); else echo "  not built, so not swapped: $n"; fi
done
old=("${kept[@]}")
for n in "${old[@]}"; do
    body="install -Dm755 /dev/stdin \"\$pkgdir/usr/bin/$n\" <<<old
    install -Dm644 /dev/stdin \"\$pkgdir/usr/lib/$n/data/x\" <<<old"
    case $n in
        forgede) body+="
    for b in forge-comp forge-daemon forge-portal forgectl forgede-session forge-de-settings; do
        install -Dm755 /dev/stdin \"\$pkgdir/usr/bin/\$b\" <<<old
    done
    install -Dm644 /dev/stdin \"\$pkgdir/usr/share/wayland-sessions/forgede.desktop\" <<<old" ;;
        forge-notes) body+="
    install -Dm755 /dev/stdin \"\$pkgdir/usr/bin/forge-notes-rec\" <<<old" ;;
        forge-gamed) body+="
    install -Dm644 /dev/stdin \"\$pkgdir/usr/lib/systemd/user/forge-gamed.service\" <<<old" ;;
        forge-thermal) body+="
    install -Dm755 /dev/stdin \"\$pkgdir/usr/bin/forge-thermal-app\" <<<old" ;;
    esac
    mk "$n" "$body"
done
# Every dependency that is not one of ours, as one package.
ours=" $(for f in "${new[@]}"; do bsdtar -xOf "$f" .PKGINFO | sed -n 's/^pkgname = //p'; done | tr '\n' ' ') "
deps=$(for f in "${new[@]}"; do bsdtar -xOf "$f" .PKGINFO | sed -n 's/^depend = //p'; done | sed 's/[<>=].*//' | sort -u |
    while read -r d; do [[ $ours == *" $d "* ]] || printf '%s ' "$d"; done)
mk deps-stand-in "" "provides=($deps)"
pm -U "$T"/old/*.pkg.tar.zst >"$T/old.log" 2>&1 || { cat "$T/old.log"; exit 1; }
cp "${new[@]}" "$T/repo/"
repo-add -q "$T/repo/forge.db.tar.gz" "$T"/repo/*.pkg.tar.zst
printf '[forge]\nServer = file://%s\n' "$T/repo" >>"$T/pacman.conf"
# One transaction, as an upgrade does it. --ask 4: yes to removing the old.
names=()
for n in $ours; do names+=("$n"); done
# --noscriptlet: a scriptlet needs a real chroot; hearth.install is tried below.
if pm -Sy --noscriptlet --ask 4 "${names[@]}" >"$T/swap.log" 2>&1; then
    ok "one transaction"
else
    tail -30 "$T/swap.log"
    bad "pacman failed"
fi

left=$(pm -Qq | grep -xF "$(printf '%s\n' "${old[@]}" | grep -vx forge-games)" || true)
[[ -z $left ]] && ok "no old package left" || bad "old packages left: $left"
# Nothing on disk that no package owns (hooks do not run here).
declare -A owned=()
while read -r p; do owned[${p#"$R"}]=1; done < <(pm -Qlq)
extra=$(cd "$R" && find . ! -type d ! -path './var/*' | sed 's/^\.//' | while read -r p; do [[ -n ${owned[$p]:-} ]] || echo "$p"; done)
[[ -z $extra ]] && ok "nothing left over" || bad "left over: $extra"
pm -Qk >"$T/qk.log" 2>&1 && ok "every packaged file is there" || { grep -v ' 0 missing' "$T/qk.log"; bad "files missing"; }
# Links lead somewhere, following each step inside the root.
leads() {
    local p=$1 t i
    for ((i = 0; i < 10; i++)); do
        [[ -L $p ]] || { [[ -e $p ]]; return; }
        t=$(readlink "$p")
        if [[ $t == /* ]]; then p="$R$t"; else p="${p%/*}/$t"; fi
    done
    return 1
}
dangling=$(cd "$R" && find usr etc -type l | while read -r l; do
    leads "$R/$l" || echo "$l -> $(readlink "$l")"
done)
[[ -z $dangling ]] && ok "no dangling links" || bad "dangling: $dangling"
cmds=()
for n in "${old[@]}"; do
    case $n in
        forgede) cmds+=(forge-comp forge-daemon forge-portal forgectl forgede-session forge-de-settings) ;;
        forge-notes) cmds+=(forge-notes forge-notes-rec) ;;
        forge-thermal) cmds+=(forge-thermal-app) ;;
        forge-themes) cmds+=(forge-themes forge-themekit) ;;
        *) cmds+=("$n") ;;
    esac
done
for c in "${cmds[@]}"; do
    [[ -L $R/usr/bin/$c ]] && leads "$R/usr/bin/$c" || bad "$c is not a working link"
done
ok "${#cmds[@]} old commands checked"

echo "== an older desktop beside them"
# utils/install-forge-2.sh renames forge.toml's pins to these ids: the older
# desktop shows a pin only if a menu entry of that id is not hidden.
while read -r new; do
    e="$R/usr/share/applications/$new.desktop"
    { [[ -f $e ]] && ! grep -qx -e NoDisplay=true -e Hidden=true "$e"; } || bad "no visible menu entry $new"
done < <(sed -n 's/^ *("org\.forgeos\.[a-z]*", "\(org\.forgeos\.[a-z]*\)"),$/\1/p' "$REPO/de/crates/forge-ipc/src/legacy.rs" |
    while read -r id; do
        # Temper comes with Hearth's install script, not a package; the launcher's
        # entry was never shown, before the rename or after, so never pinned.
        [[ $id == org.forgeos.temper || $id == org.forgeos.firesteel || $ours != *" ${id##*.} "* ]] || echo "$id"
    done)
ok "renamed apps have their entries"
# The older desktop's session wants forge-gamed.service.
[[ $(readlink "$R/usr/lib/systemd/user/forge-gamed.service") == *firebrand-daemon.service ]] &&
    ok "forge-gamed.service is firebrand-daemon's" || bad "no forge-gamed.service for the older session"

echo "== hearth.install"
# A remembered session under the old login entry becomes Hearth's.
hearth=("$OUT"/pkgs/hearth-*.pkg.tar.zst)
bsdtar -xOf "${hearth[0]}" .INSTALL >"$T/hearth.install"
mkdir -p "$T/sddm"
printf '[Last]\nSession=/usr/share/wayland-sessions/forgede.desktop\nUser=someone\n' >"$T/sddm/state.conf"
bwrap --dev-bind / / --bind "$T/sddm" /var/lib/sddm bash -c '. "$1"; post_install' _ "$T/hearth.install"
grep -qx 'Session=/usr/share/wayland-sessions/hearth.desktop' "$T/sddm/state.conf" && grep -qx User=someone "$T/sddm/state.conf" &&
    ok "remembered session moved" || bad "state.conf: $(cat "$T/sddm/state.conf")"

echo
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
