#!/usr/bin/env bash
# Installs Forge OS 2.0 on a machine that has an older ForgeDE installed by
# hand and apps from utils/dev-install-app.sh: Hearth next to the old desktop
# (which stays on the login screen), and every app as a package.
#
#   utils/install-forge-2.sh             back up, then install
#   utils/install-forge-2.sh --dry-run   list every change, make none
#   utils/install-forge-2.sh --undo      put everything back as it was before
#   utils/install-forge-2.sh --with-editors [--dry-run]
#                                        also Smithy and Drophammer, which
#                                        bring Neovim and Emacs with them
#
# Run it as yourself, not with sudo: it asks for your password when needed.
# It installs what utils/build-forge-2.sh built (de/target/forge-2); it
# downloads nothing itself, only pacman does, after asking.
#
# Backups go to ~/forge-2-backups/<date_time>/, one per run, never reused.
#
# For testing: FORGE_ROOT puts every system path under another folder.
set -euo pipefail
shopt -s nullglob
export LC_ALL=C.UTF-8

REPO="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
OUT="${FORGE_2_OUT:-$REPO/de/target/forge-2}"
ROOT="${FORGE_ROOT:-}"
ROOT="${ROOT%/}"
BACKUPS="$HOME/forge-2-backups"

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nStopped: %b\n' "$*" >&2; exit 1; }
# The part under HOME, shared with the update over the air: exists, ask, repin,
# home_plan, home_backup, home_remove, keep_pins, home_undo.
# shellcheck source=../de/session/forge-home-2
source "$REPO/de/session/forge-home-2"

pm() {
    if [[ -n $ROOT ]]; then
        pacman --root "$ROOT" --dbpath "$ROOT/var/lib/pacman" --logfile "$ROOT/var/log/pacman.log" \
            --cachedir "$ROOT/var/cache/pacman/pkg" "$@"
    else
        pacman "$@"
    fi
}
spm() {
    if [[ -n $ROOT ]]; then
        sudo pacman --root "$ROOT" --dbpath "$ROOT/var/lib/pacman" --logfile "$ROOT/var/log/pacman.log" \
            --cachedir "$ROOT/var/cache/pacman/pkg" "$@"
    else
        sudo pacman "$@"
    fi
}

mode=install editors=0
for a in "$@"; do
    case $a in
        --dry-run | --undo)
            [[ $mode == install ]] || die "one of --dry-run and --undo at a time"
            mode=${a#--}
            mode=${mode/dry-run/dry}
            ;;
        --with-editors) editors=1 ;;
        *) die "unknown option $a (--dry-run, --undo or --with-editors)" ;;
    esac
done
((editors == 0)) || [[ $mode != undo ]] || die "--undo takes back whatever was installed: run it alone"
((EUID != 0)) || die "run it without sudo: utils/install-forge-2.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/forge-2.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

conf="$HOME/.config/forge/forge.toml"

# What the permission broker writes is the user's: no run of this removes it.
permissions_kept="Your app permissions (~/.local/state/touchstone) and the files of boxed apps
(~/.local/share/touchstone) are yours: --undo keeps them."

# ------------------------------------------------------------------- undo ---
# A backup folder holds: system.tar and home.tar (everything that was changed
# or removed), settings.tar (~/.config/forge), forge.toml.orig and .new with
# pins-renamed, new-files-{system,home} and new-dirs-{system,home} (what did not
# exist), and packages-{added,before,deps}. "complete" is written once the backup is
# whole, before anything is changed.
undo_one() {
    local b=$1 p d
    say "Undoing the install of $(basename "$b")"
    local added=()
    while read -r p; do
        pm -Qq "$p" >/dev/null 2>&1 && added+=("$p")
    done <"$b/packages-added"
    # -dd: they depend on each other and on what goes back afterwards.
    ((${#added[@]} == 0)) || spm -Rdd --noconfirm "${added[@]}"
    # The system packages the install brought in. Not forced: one that
    # something installed since then needs keeps them all.
    local deps=()
    while read -r p; do
        pm -Qq "$p" >/dev/null 2>&1 && deps+=("$p")
    done <"$b/packages-deps"
    ((${#deps[@]} == 0)) || spm -R --noconfirm "${deps[@]}" ||
        echo "Left installed (something else needs them): ${deps[*]}"
    # A package that was there before gets its database entry back exactly.
    while read -r p; do
        local now
        now="$(pm -Q "$p" 2>/dev/null | tr ' ' '-')" || continue
        [[ -z $now ]] || sudo rm -rf "$ROOT/var/lib/pacman/local/$now"
    done <"$b/packages-before"
    while IFS= read -r -d '' p; do sudo rm -f "$ROOT$p"; done <"$b/new-files-system"
    [[ ! -s $b/system.tar ]] || sudo tar -xpf "$b/system.tar" -C "${ROOT:-/}"
    while IFS= read -r -d '' d; do sudo rmdir "$ROOT$d" 2>/dev/null || true; done <"$b/new-dirs-system"
    home_undo "$b"
    date >"$b/undone"
}

if [[ $mode == undo ]]; then
    todo=()
    for b in "$BACKUPS"/*/; do
        # ota-*: made at login by forge-home-2, which also puts them back.
        [[ ${b##"$BACKUPS"/} != ota-* && -f ${b}complete && ! -f ${b}undone ]] && todo=("${b%/}" "${todo[@]}")
    done
    ((${#todo[@]})) || die "no install to undo in $BACKUPS"
    echo "This puts back everything as it was before Forge OS 2.0 was installed,"
    echo "from ${#todo[@]} backup(s), newest first:"
    printf '  %s\n' "${todo[@]}"
    ask "Go back?" || exit 0
    [[ ! -e $ROOT/var/lib/pacman/db.lck ]] || die "pacman is busy (or was killed: $ROOT/var/lib/pacman/db.lck)"
    trap 'printf "\nThe undo stopped early. Fix what is said above and run it again: %s --undo\n" "$0" >&2' ERR
    set -E
    for b in "${todo[@]}"; do undo_one "$b"; done
    systemctl --user daemon-reload 2>/dev/null || true
    say "Put back. Save your work, log out and log in again."
    echo "$permissions_kept"
    exit 0
fi

# ---------------------------------------------------------------- the build ---
[[ -f $OUT/pkgs/SHA256SUMS ]] || die "nothing built in $OUT. Run: utils/build-forge-2.sh"
(cd "$OUT/pkgs" && sha256sum --quiet -c SHA256SUMS) || die "a built package is damaged: build it again"

source_paths() { # package name
    case $1 in
        hearth) echo de packages/hearth apps/forge_ui apps/common apps/forge_widget_kit apps/daymark \
            profile/airootfs/usr/local/bin/forge-theme-sync ;;
        forge-games) echo games packages/forge-games ;;
        smithy | drophammer | forge-search) echo "packages/$1" ;;
        firebrand-daemon | meniscus | prospector) echo "apps/$1" apps/common ;;
        striker) echo apps/striker apps/forge_ui apps/common de/crates/forge-ipc de/Cargo.toml de/Cargo.lock ;;
        *) echo "apps/$1" apps/forge_ui apps/common ;;
    esac
}

declare -A pkgfile
stale=()
for f in "$OUT"/pkgs/*.pkg.tar.zst; do
    info="$(bsdtar -xOqf "$f" .PKGINFO)"
    name="$(sed -n 's/^pkgname = //p' <<<"$info")"
    # The editors only when asked for: what they depend on is large.
    [[ $editors == 1 || ($name != smithy && $name != drophammer) ]] || continue
    pkgfile[$name]=$f
    # The commit; the version of Forge it was built for may follow.
    built=""; read -r built _ 2>/dev/null <"$OUT/pkgs/$name.head" || true
    read -ra paths <<<"$(source_paths "$name")"
    if [[ -z $built ]] || ! git -C "$REPO" diff --quiet "$built" HEAD -- "${paths[@]}" 2>/dev/null; then
        stale+=("$name")
    fi
done
((${#stale[@]} == 0)) || die "the build is older than the code for: ${stale[*]}
Run: utils/build-forge-2.sh ${stale[*]}"
[[ -n ${pkgfile[hearth]:-} ]] || die "Hearth is not built. Run: utils/build-forge-2.sh hearth"
missing_apps=()
for n in prospector ingot etch daymark bloomery firebrand-daemon firebrand forge-games cinder hallmark patina \
    quench firesteel firstheat meniscus tongs bellows striker forge-search diecast weld smelter anvil mould stockpile foundry forge-tier forge-groups forge-start forge-login forge-firewall rekindle; do
    [[ -n ${pkgfile[$n]:-} ]] || missing_apps+=("$n")
done
((${#missing_apps[@]} == 0)) || die "not built: ${missing_apps[*]}. Run: utils/build-forge-2.sh ${missing_apps[*]}"
if ((editors)); then
    for n in smithy drophammer; do [[ -n ${pkgfile[$n]:-} ]] || missing_apps+=("$n"); done
    ((${#missing_apps[@]} == 0)) || die "not built: ${missing_apps[*]}. Run: utils/build-forge-2.sh ${missing_apps[*]}
(their build needs: sudo pacman -S --needed neovim tree-sitter-cli emacs-wayland enchant)"
fi
no_editors="The editors (Smithy on Neovim, Drophammer on Emacs) are left out: --with-editors adds them."
de="$OUT/work/de"
[[ -x $de/tools/install.sh && -x $de/target/release/hearth-comp ]] || die "Hearth's build is not in $de"

apps=()
for n in "${!pkgfile[@]}"; do [[ $n == hearth ]] || apps+=("$n"); done
mapfile -t apps < <(printf '%s\n' "${apps[@]}" | sort)

# ------------------------------------------------------------ dependencies ---
deps=()
declare -A ours=([hearth]=1)
for n in "${apps[@]}"; do ours[$n]=1; done
while read -r d; do
    [[ -n ${ours[${d%%[<>=]*}]:-} ]] || deps+=("$d")
done < <(for f in "${pkgfile[@]}"; do bsdtar -xOqf "$f" .PKGINFO | sed -n 's/^depend = //p'; done | sort -u)
mapfile -t need < <(pm -T "${deps[@]}" || true)
# Not required, but without them a new app can do only half its job.
extras=(sshfs ggml-vulkan)
mapfile -t want < <(pm -T "${extras[@]}" || true)

# --------------------------------------------------------------- the plan ---
# Hearth: what its install script writes, found by installing into a folder.
stage="$tmp/stage"
"$de/tools/install.sh" /usr "$stage" >/dev/null

declare -A sys=() newsys=() homes=() newhome=() overwrite=()
kept=()
# An older copy of the theme sync in /usr/local/bin is found before the new one:
# it is backed up and becomes a link to the new one.
sync_old=/usr/local/bin/forge-theme-sync
relink=0
if exists "$ROOT$sync_old" && [[ "$(readlink "$ROOT$sync_old" || true)" != /usr/bin/forge-theme-sync ]]; then
    relink=1
    sys[$sync_old]=1
fi
while IFS= read -r -d '' f; do
    p="${f#"$stage"}"
    # The old desktop's own names are left alone where something is there.
    case $p in
        /usr/bin/forge-comp | /usr/bin/forge-daemon | /usr/bin/forge-portal | /usr/bin/forgectl | /usr/bin/forgede-session | /usr/bin/forge-de-settings)
            if exists "$ROOT$p" && [[ "$(readlink "$ROOT$p" || true)" != "$(readlink "$f")" ]]; then
                kept+=("$p")
                continue
            fi
            ;;
        /usr/share/wayland-sessions/forgede.desktop)
            if exists "$ROOT$p" && ! grep -qx Exec=hearth-session "$ROOT$p"; then
                kept+=("$p")
                continue
            fi
            ;;
    esac
    if exists "$ROOT$p"; then sys[$p]=1; else newsys[$p]=1; fi
done < <(find "$stage" ! -type d -print0)

# The packages: their files, what they replace, and who owns what is there.
declare -A installed=() owner=()
while read -r n v; do installed[$n]=$v; done < <(pm -Q)
added=() before=() replaced=()
for n in "${apps[@]}"; do
    if [[ -n ${installed[$n]:-} ]]; then before+=("$n"); else added+=("$n"); fi
    info="$(bsdtar -xOqf "${pkgfile[$n]}" .PKGINFO)"
    while read -r old; do
        if [[ $old != "$n" && -n ${installed[$old]:-} && " ${replaced[*]} " != *" $old "* ]]; then
            replaced+=("$old")
            before+=("$old")
        fi
    done < <(sed -n 's/^\(replaces\|conflict\) = \([^<>=]*\).*/\2/p' <<<"$info")
done
leaving=()
for n in "${before[@]}"; do
    while IFS= read -r p; do
        p="${p#"$ROOT"}"
        [[ $p == */ ]] && continue
        owner[$p]=$n
        exists "$ROOT$p" && sys[$p]=1
        leaving+=("$p")
    done < <(pm -Qlq "$n")
done
while IFS= read -r line; do
    n=${line%% *} p=${line#* }
    p="${p#"$ROOT"}"
    [[ $p == */ || -n ${owner[$p]:-} ]] || owner[$p]=$n
done < <(pm -Ql)

declare -A packaged=()
for n in "${apps[@]}"; do
    while IFS= read -r p; do
        [[ $p == .* || $p == */ ]] && continue
        p="/$p"
        [[ -z ${packaged[$p]:-} ]] || die "$n and ${packaged[$p]} both have $p"
        packaged[$p]=$n
        [[ -z ${sys[$p]:-}${newsys[$p]:-} || -n ${owner[$p]:-} ]] || die "$n and Hearth both have $p"
        if exists "$ROOT$p"; then
            sys[$p]=1
            unset "newsys[$p]"
            o=${owner[$p]:-}
            if [[ -z $o ]]; then
                overwrite[$p]=1
            elif [[ " ${before[*]} " != *" $o "* ]]; then
                die "$p belongs to the package $o, which $n does not replace"
            fi
        else
            newsys[$p]=1
        fi
    done < <(bsdtar -tf "${pkgfile[$n]}")
done
gone=()
for p in "${leaving[@]}"; do [[ -n ${packaged[$p]:-} ]] || gone+=("$p"); done
# What Hearth's install script deletes before writing: backed up like the rest.
for d in /usr/bin/{forgede-kwin-session,forge-kwin} /usr/share/wayland-sessions/forgede-kwin.desktop \
    /usr/share/applications/org.forgeos.kwin.desktop /usr/lib/qt6/plugins/org.kde.kdecoration3/org.forgeos.decoration.so \
    /usr/share/plasma/shells/org.forgeos.lockscreen /usr/share/doc/hearth/adr /usr/lib/hearth/{shell,settings}; do
    exists "$ROOT$d" || continue
    while IFS= read -r -d '' p; do
        p="${p#"$ROOT"}"
        [[ -n ${sys[$p]:-} ]] && continue
        sys[$p]=1
        gone+=("$p")
    done < <(find "$ROOT$d" ! -type d -print0)
done
# Anything else in /usr/local/bin that wins over a command installed here.
for p in "${!sys[@]}" "${!newsys[@]}"; do
    l="/usr/local/bin/${p##*/}"
    [[ $p == /usr/bin/* && $l != "$sync_old" ]] && exists "$ROOT$l" && kept+=("$l (found before the new $p)")
done

home_plan "${apps[@]}"

sorted() { local n=$1; local -n m=$n; ((${#m[@]})) && printf '%s\n' "${!m[@]}" | sort; }

# ----------------------------------------------------------------- report ---
report() {
    local p
    echo "Packages installed (pacman -U): ${apps[*]}"
    ((editors)) || echo "$no_editors"
    ((${#replaced[@]} == 0)) || echo "Packages replaced by the renamed ones: ${replaced[*]}"
    ((${#need[@]} == 0)) || echo "Missing system packages (needed): ${need[*]}"
    ((${#want[@]} == 0)) || echo "Missing system packages (optional): ${want[*]}"
    echo
    echo "System files overwritten (backed up first):"
    while IFS= read -r p; do
        [[ " ${gone[*]} " == *" $p "* ]] || echo "  $p${overwrite[$p]:+   (not from a package: taken over)}"
    done < <(sorted sys)
    ((relink == 0)) || echo "Becomes a link to /usr/bin/forge-theme-sync: $sync_old"
    echo "System files removed (backed up first):"
    printf '  %s\n' "${gone[@]}"
    echo "Old desktop files left as they are:"
    printf '  %s\n' "${kept[@]}"
    echo "New system files:"
    while IFS= read -r p; do echo "  $p"; done < <(sorted newsys)
    if [[ -s $tmp/pins-renamed ]]; then
        echo "Renamed in ~/.config/forge/forge.toml (pins and window rules), so both desktops find them:"
        sort "$tmp/pins-renamed" | sed 's/^\([^ ]*\) /  \1 -> /'
    fi
    echo "In your home, removed (backed up first):"
    printf '  %s\n' "${remove_home[@]}"
    echo "In your home, left as they are:"
    printf '  %s\n' "${kept_home[@]}"
    echo "In your home, new or rewritten:"
    for p in "${!newhome[@]}" "${caches[@]}"; do echo "  $p"; done | sort -u
    echo "$permissions_kept"
    ((enable_daemon == 0)) || echo "User service enabled: firebrand-daemon.service (was forge-gamed.service)"
}

if [[ $mode == dry ]]; then
    report
    echo
    echo "Dry run: nothing was changed."
    exit 0
fi

# ---------------------------------------------------------------- install ---
report >"$tmp/plan.txt"
say "Forge OS 2.0"
cat <<END
Installs Hearth beside your old desktop (which stays on the login screen) and
${#apps[@]} apps as packages.
  overwrites ${#sys[@]} system files, adds ${#newsys[@]}
  replaces the packages: ${replaced[*]:-none}
  removes ${#remove_home[@]} old developer installs under your home (not your data)
  renames $(wc -l <"$tmp/pins-renamed") app ids in your dock and panel pins (~/.config/forge/forge.toml)
  missing packages to install with pacman: ${need[*]:-none} ${want[*]:+(optional: ${want[*]})}
Everything changed or removed is backed up first; --undo puts it back.
The full list: utils/install-forge-2.sh --dry-run
$( ((editors)) || echo "$no_editors")
Open Forge apps may stop working until you log in again, so save your work.
END
ask "Install now?" || exit 0

# Before anything is done: pacman free, and room for the backup and the files.
[[ ! -e $ROOT/var/lib/pacman/db.lck ]] || die "pacman is busy (or was killed: $ROOT/var/lib/pacman/db.lck); nothing was changed."
bytes() { # NUL-separated paths on stdin: what they take
    { du -scB1 --files0-from=- 2>/dev/null || true; } | tail -n1 | cut -f1
}
need_backup=$({
    for p in "${!sys[@]}"; do printf '%s\0' "$ROOT$p"; done
    for p in "${!homes[@]}" "$HOME/.config/forge"; do ! exists "$p" || printf '%s\0' "$p"; done
} | bytes)
need_system=$(du -sB1 "$stage" | cut -f1)
for n in "${apps[@]}"; do
    s=$(bsdtar -xOqf "${pkgfile[$n]}" .PKGINFO | sed -n 's/^size = //p')
    need_system=$((need_system + ${s:-0}))
done
# Some to spare, for pacman's records and what the estimate misses.
spare=$((200 * 1024 * 1024))
room() { # folder, bytes
    local free
    free=$(df --output=avail -B1 "$1" | tail -n1)
    ((free >= $2 + spare)) || die "not enough room where $1 is: $((($2 + spare) / 1048576)) MiB needed, $((free / 1048576)) MiB free.
Nothing was changed."
}
if [[ $(stat -c %d "$HOME") == $(stat -c %d "${ROOT:-/}/usr") ]]; then
    room "$HOME" $((need_backup + need_system))
else
    room "$HOME" "$need_backup"
    room "${ROOT:-/}/usr" "$need_system"
fi

# What pacman adds now is noted, so that --undo can take it out again.
pm -Qq | sort >"$tmp/had"
if ((${#need[@]})); then
    say "Missing system packages (pacman asks before it installs them)"
    spm -S --needed "${need[@]}" || die "the needed packages were not installed; nothing was changed.
If the download failed, your package lists are old: run sudo pacman -Syu, then try again."
fi
if ((${#want[@]})); then
    say "Optional packages (say no to go on without them)"
    spm -S --needed "${want[@]}" || echo "Going on without: ${want[*]}"
fi

say "1/3 Backup"
mkdir -p "$BACKUPS"
stamp="$(date +%Y-%m-%d_%H%M%S)"
B="$BACKUPS/$stamp"
i=2
until mkdir "$B" 2>/dev/null; do
    [[ -e $B ]] || die "cannot make $B; nothing was changed"
    B="$BACKUPS/${stamp}_$i"
    i=$((i + 1))
done
# A half-made backup is of no use and may be what filled the disk.
no_backup() {
    rm -rf "$B"
    printf '\nThe backup failed (disk full?). None of your files were changed.\n' >&2
}
trap no_backup ERR
trap 'no_backup; exit 130' INT TERM HUP
set -E
cp "$tmp/plan.txt" "$B/plan.txt"
cp "$tmp/pins-renamed" "$B/pins-renamed"
pm -Qq | sort | comm -13 "$tmp/had" - >"$B/packages-deps"

new_dirs "$ROOT" "${!newsys[@]}" >"$B/new-dirs-system"
: >"$B/new-files-system"
((${#newsys[@]} == 0)) || printf '%s\0' "${!newsys[@]}" >"$B/new-files-system"
printf '%s\n' "${added[@]}" | sed '/^$/d' >"$B/packages-added"
printf '%s\n' "${before[@]}" | sed '/^$/d' >"$B/packages-before"

syslist=()
while IFS= read -r p; do syslist+=("${p#/}"); done < <(sorted sys)
for n in "${before[@]}"; do syslist+=("var/lib/pacman/local/$n-${installed[$n]}"); done
if ((${#syslist[@]})); then
    printf '%s\0' "${syslist[@]}" >"$tmp/system.list"
    sudo tar -cpf "$B/system.tar" -C "${ROOT:-/}" --null -T "$tmp/system.list"
fi
home_backup "$B"
for t in "$B"/*.tar; do tar -tf "$t" >/dev/null || { no_backup; die "the backup cannot be read"; }; done
touch "$B/complete"
echo "Backup: $B"

stopped() { # what stopped it
    trap - ERR
    keep_pins "$B" || echo "Could not rename the pins in $conf." >&2
    printf '\n%s Send the text above to Claude.\nTo put everything back: %s --undo\n' "$1" "$0" >&2
}
trap 'stopped "Stopped by an error (line $LINENO)."' ERR
trap 'stopped "Stopped."; exit 130' INT TERM HUP

say "2/3 Desktop"
sudo "$de/tools/install.sh" /usr "$ROOT"
((relink == 0)) || sudo ln -sfn /usr/bin/forge-theme-sync "$ROOT$sync_old"

say "3/3 Apps"
over=()
for p in "${!overwrite[@]}"; do over+=(--overwrite "${p#/}"); done
files=()
for n in "${apps[@]}"; do files+=("${pkgfile[$n]}"); done
# Hearth is installed by its own script, not as a package (it must leave the
# old desktop's files), so pacman is told it is there. --ask 4: yes to
# removing the packages the renamed ones replace (listed above).
hearth_version="$(bsdtar -xOqf "${pkgfile[hearth]}" .PKGINFO | sed -n 's/^pkgver = //p')"
spm -U --noconfirm --ask 4 --assume-installed "hearth=$hearth_version" "${over[@]}" "${files[@]}"

# The old installs go only now that the new ones are there.
for n in "${apps[@]}"; do pm -Qq "$n" >/dev/null || { keep_pins "$B"; die "$n did not install"; }; done
[[ -x $ROOT/usr/bin/etch-rec ]] || { keep_pins "$B"; die "etch-rec is not in place"; }
home_remove
# Last, once the new entries are there.
keep_pins "$B"
systemctl --user daemon-reload 2>/dev/null || true

say "Done"
cat <<END
1. Save your work and log out.
2. On the login screen choose Hearth and log in. Your old desktop is still
   there as ForgeDE.

Black or frozen screen: Ctrl+Alt+F3, log in, run: sudo systemctl restart sddm
Then choose ForgeDE. To go back completely: $0 --undo
Phones (Weld) need ports 1714-1764 open if you run a firewall.
END
