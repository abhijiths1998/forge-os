#!/usr/bin/env bash
# Installs Forge OS 2.0 on a machine that has an older ForgeDE installed by
# hand and apps from utils/dev-install-app.sh: Hearth next to the old desktop
# (which stays on the login screen), and every app as a package.
#
#   utils/install-forge-2.sh             back up, then install
#   utils/install-forge-2.sh --dry-run   list every change, make none
#   utils/install-forge-2.sh --undo      put everything back as it was before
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
ask() { local a; read -r -p "$1 [y/N] " a || a=""; [[ "$a" == [yY]* ]]; }
exists() { [[ -e "$1" || -L "$1" ]]; }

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

mode=install
case "${1:-}" in
    "") ;;
    --dry-run) mode=dry ;;
    --undo) mode=undo ;;
    *) die "unknown option $1 (--dry-run or --undo)" ;;
esac
(($# <= 1)) || die "one option at a time"
((EUID != 0)) || die "run it without sudo: utils/install-forge-2.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/forge-2.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# ------------------------------------------------------------------- undo ---
# A backup folder holds: system.tar and home.tar (everything that was changed
# or removed), settings.tar (~/.config/forge), new-files-{system,home} and new-dirs-{system,home} (what did not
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
    while IFS= read -r -d '' p; do rm -f "$p"; done <"$b/new-files-home"
    [[ ! -s $b/home.tar ]] || tar -xpf "$b/home.tar" -C "$HOME"
    while IFS= read -r -d '' d; do rmdir "$d" 2>/dev/null || true; done <"$b/new-dirs-home"
    # Not unasked: this would lose what was set since.
    if [[ -s $b/settings.tar ]] && ! tar -df "$b/settings.tar" -C "$HOME" >/dev/null 2>&1; then
        echo "Your desktop settings (~/.config/forge) have changed since the install."
        if ask "Put the settings from before it back too?"; then
            mkdir -p "$HOME/.config"
            exists "$HOME/.config/forge" && mv "$HOME/.config/forge" "$b/settings-at-undo-$(date +%H%M%S)"
            tar -xpf "$b/settings.tar" -C "$HOME"
        else
            echo "Kept as they are. The earlier ones: $b/settings.tar"
        fi
    fi
    date >"$b/undone"
}

if [[ $mode == undo ]]; then
    todo=()
    for b in "$BACKUPS"/*/; do
        [[ -f ${b}complete && ! -f ${b}undone ]] && todo=("${b%/}" "${todo[@]}")
    done
    ((${#todo[@]})) || die "no install to undo in $BACKUPS"
    echo "This puts back everything as it was before Forge OS 2.0 was installed,"
    echo "from ${#todo[@]} backup(s), newest first:"
    printf '  %s\n' "${todo[@]}"
    ask "Go back?" || exit 0
    for b in "${todo[@]}"; do undo_one "$b"; done
    systemctl --user daemon-reload 2>/dev/null || true
    say "Put back. Save your work, log out and log in again."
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
        smithy | drophammer) echo "packages/$1" ;;
        firebrand-daemon | meniscus | prospector) echo "apps/$1" apps/common ;;
        striker) echo apps/striker apps/forge_ui apps/common de/crates/forge-ipc de/Cargo.toml de/Cargo.lock ;;
        *) echo "apps/$1" apps/forge_ui apps/common ;;
    esac
}

declare -A pkgfile
stale=()
for f in "$OUT"/pkgs/*.pkg.tar.zst; do
    info="$(bsdtar -xOf "$f" .PKGINFO)"
    name="$(sed -n 's/^pkgname = //p' <<<"$info")"
    pkgfile[$name]=$f
    built="$(cat "$OUT/pkgs/$name.head" 2>/dev/null || true)"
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
    quench firesteel firstheat meniscus tongs bellows striker diecast weld smelter; do
    [[ -n ${pkgfile[$n]:-} ]] || missing_apps+=("$n")
done
((${#missing_apps[@]} == 0)) || die "not built: ${missing_apps[*]}. Run: utils/build-forge-2.sh ${missing_apps[*]}"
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
done < <(for f in "${pkgfile[@]}"; do bsdtar -xOf "$f" .PKGINFO | sed -n 's/^depend = //p'; done | sort -u)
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
    info="$(bsdtar -xOf "${pkgfile[$n]}" .PKGINFO)"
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

# The renamed apps' developer installs under ~/.local, which win over the
# system's. Only those of an app installed now; only what is really the dev
# install (a link into its bundle, an entry that runs something under HOME).
# Notes, models, libraries and profiles under ~/.local/share are not touched.
declare -A old_names=(
    [prospector]="forge-browser" [ingot]="forge-files" [etch]="forge-notes" [daymark]="forge-calendar"
    [bloomery]="forge-store" [firebrand]="forge-gaming" [firebrand-daemon]="forge-gamed" [cinder]="forge-arcade"
    [hallmark]="forge-shot" [patina]="forge-themes" [quench]="forge-thermal" [firesteel]="forge-launcher"
    [firstheat]="forge-welcome" [smithy]="forge-code" [drophammer]="forge-emacs")
declare -A old_cmds=([forge-notes]="forge-notes forge-notes-rec forge-notes-de" [forge-themes]="forge-themes forge-themekit"
    [forge-thermal]="forge-thermal-app")
declare -A old_ids=(
    [forge-browser]=browser [forge-files]=files [forge-notes]=notes [forge-calendar]="calendar calendar-autostart"
    [forge-store]=store [forge-gaming]=gaming [forge-arcade]=arcade [forge-shot]=shot
    [forge-themes]="themes themekit wallpapers" [forge-thermal]=thermal [forge-launcher]="launcher launcher-autostart"
    [forge-welcome]=welcome [forge-code]=code [forge-emacs]=emacs)

remove_home=() kept_home=()
drop() { # a file, link or folder under HOME that goes
    remove_home+=("$1")
}
for n in "${apps[@]}"; do
    old=${old_names[$n]:-}
    [[ -n $old ]] || continue
    [[ -d $HOME/.local/lib/$old && ! -L $HOME/.local/lib/$old ]] && drop "$HOME/.local/lib/$old"
    for c in ${old_cmds[$old]:-$old}; do
        l="$HOME/.local/bin/$c"
        exists "$l" || continue
        t="$(readlink "$l" || true)"
        if [[ $t == "$HOME/.local/lib/"* || ($old == forge-gamed && $t == */forge-gamed/build/forge-gamed) ]]; then
            drop "$l"
        else
            kept_home+=("$l (not a developer install's link)")
        fi
    done
    for id in ${old_ids[$old]:-}; do
        for e in "$HOME/.local/share/applications/org.forgeos.$id.desktop" "$HOME/.config/autostart/org.forgeos.$id.desktop"; do
            [[ -f $e ]] || continue
            if grep -q "^Exec=$HOME/\.local/" "$e"; then drop "$e"; else kept_home+=("$e (does not run a developer install)"); fi
        done
    done
done
# The old game daemon's own unit runs the developer build; the package's
# firebrand-daemon.service takes over.
units="$HOME/.config/systemd/user"
enable_daemon=0
if [[ -n ${pkgfile[firebrand-daemon]:-} && -f $units/forge-gamed.service ]] &&
    grep -q "^ExecStart=\($HOME\|%h\)/" "$units/forge-gamed.service"; then
    drop "$units/forge-gamed.service"
    wants="$units/graphical-session.target.wants"
    if exists "$wants/forge-gamed.service"; then
        drop "$wants/forge-gamed.service"
        enable_daemon=1
    fi
fi
new_link="$units/graphical-session.target.wants/firebrand-daemon.service"
((enable_daemon)) && ! exists "$new_link" && newhome[$new_link]=1
# Caches this rewrites: kept in the backup so undo is exact.
caches=()
if [[ -d $HOME/.local/share/applications ]]; then
    caches=("$HOME/.local/share/applications"/{mimeinfo,intent}.cache)
    for c in "${caches[@]}"; do
        if exists "$c"; then homes[$c]=1; else newhome[$c]=1; fi
    done
fi
for p in "${remove_home[@]}"; do homes[$p]=1; done

sorted() { local n=$1; local -n m=$n; ((${#m[@]})) && printf '%s\n' "${!m[@]}" | sort; }

# ----------------------------------------------------------------- report ---
report() {
    local p
    echo "Packages installed (pacman -U): ${apps[*]}"
    ((${#replaced[@]} == 0)) || echo "Packages replaced by the renamed ones: ${replaced[*]}"
    ((${#need[@]} == 0)) || echo "Missing system packages (needed): ${need[*]}"
    ((${#want[@]} == 0)) || echo "Missing system packages (optional): ${want[*]}"
    echo
    echo "System files overwritten (backed up first):"
    for p in $(sorted sys); do
        [[ " ${gone[*]} " == *" $p "* ]] || echo "  $p${overwrite[$p]:+   (not from a package: taken over)}"
    done
    echo "System files removed with the replaced packages (backed up first):"
    printf '  %s\n' "${gone[@]}"
    echo "Old desktop files left as they are:"
    printf '  %s\n' "${kept[@]}"
    echo "New system files:"
    for p in $(sorted newsys); do echo "  $p"; done
    echo "In your home, removed (backed up first):"
    printf '  %s\n' "${remove_home[@]}"
    echo "In your home, left as they are:"
    printf '  %s\n' "${kept_home[@]}"
    echo "In your home, new or rewritten:"
    for p in "${!newhome[@]}" "${caches[@]}"; do echo "  $p"; done | sort -u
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
  missing packages to install with pacman: ${need[*]:-none} ${want[*]:+(optional: ${want[*]})}
Everything changed or removed is backed up first; --undo puts it back.
The full list: utils/install-forge-2.sh --dry-run
Open Forge apps may stop working until you log in again, so save your work.
END
ask "Install now?" || exit 0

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
    B="$BACKUPS/${stamp}_$i"
    i=$((i + 1))
done
cp "$tmp/plan.txt" "$B/plan.txt"
pm -Qq | sort | comm -13 "$tmp/had" - >"$B/packages-deps"

# Folders that do not exist yet, deepest first, so undo can take them away.
new_dirs() { # root, then paths
    local r=$1 p d
    shift
    for p in "$@"; do
        d=${p%/*}
        while [[ -n $d ]] && ! exists "$r$d"; do
            printf '%s\n' "$d"
            d=${d%/*}
        done
    done | sort -ru | tr '\n' '\0'
}
new_dirs "$ROOT" "${!newsys[@]}" >"$B/new-dirs-system"
new_dirs "" "${!newhome[@]}" >"$B/new-dirs-home"
: >"$B/new-files-system"
: >"$B/new-files-home"
((${#newsys[@]} == 0)) || printf '%s\0' "${!newsys[@]}" >"$B/new-files-system"
((${#newhome[@]} == 0)) || printf '%s\0' "${!newhome[@]}" >"$B/new-files-home"
printf '%s\n' "${added[@]}" | sed '/^$/d' >"$B/packages-added"
printf '%s\n' "${before[@]}" | sed '/^$/d' >"$B/packages-before"

syslist=()
for p in $(sorted sys); do syslist+=("${p#/}"); done
for n in "${before[@]}"; do syslist+=("var/lib/pacman/local/$n-${installed[$n]}"); done
if ((${#syslist[@]})); then
    printf '%s\0' "${syslist[@]}" >"$tmp/system.list"
    sudo tar -cpf "$B/system.tar" -C "${ROOT:-/}" --null -T "$tmp/system.list"
fi
if ((${#homes[@]})); then
    for p in "${!homes[@]}"; do printf '%s\0' "${p#"$HOME"/}"; done >"$tmp/home.list"
    tar -cpf "$B/home.tar" -C "$HOME" --null -T "$tmp/home.list"
fi
# The desktop's settings: the old desktop and Hearth share them, and Hearth adds
# its new shortcuts at the first login.
[[ ! -d $HOME/.config/forge ]] || tar -cpf "$B/settings.tar" -C "$HOME" .config/forge
for t in "$B"/*.tar; do tar -tf "$t" >/dev/null || die "the backup $t cannot be read; nothing was changed"; done
touch "$B/complete"
echo "Backup: $B"

trap 'printf "\nStopped by an error (line %s). Send the text above to Claude.\nTo put everything back: %s --undo\n" "$LINENO" "$0" >&2' ERR
set -E

say "2/3 Desktop"
sudo "$de/tools/install.sh" /usr "$ROOT"

say "3/3 Apps"
over=()
for p in "${!overwrite[@]}"; do over+=(--overwrite "${p#/}"); done
files=()
for n in "${apps[@]}"; do files+=("${pkgfile[$n]}"); done
# Hearth is installed by its own script, not as a package (it must leave the
# old desktop's files), so pacman is told it is there. --ask 4: yes to
# removing the packages the renamed ones replace (listed above).
hearth_version="$(bsdtar -xOf "${pkgfile[hearth]}" .PKGINFO | sed -n 's/^pkgver = //p')"
spm -U --noconfirm --ask 4 --assume-installed "hearth=$hearth_version" "${over[@]}" "${files[@]}"

# The old installs go only now that the new ones are there.
for n in "${apps[@]}"; do pm -Qq "$n" >/dev/null || die "$n did not install"; done
[[ -x $ROOT/usr/bin/etch-rec ]] || die "etch-rec is not in place"
for p in "${remove_home[@]}"; do rm -rf "$p"; done
if ((enable_daemon)); then
    mkdir -p "${new_link%/*}"
    ln -sfn /usr/lib/systemd/user/firebrand-daemon.service "$new_link"
fi
[[ ! -d $HOME/.local/share/applications ]] || update-desktop-database "$HOME/.local/share/applications" || true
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
