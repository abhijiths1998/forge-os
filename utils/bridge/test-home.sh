#!/usr/bin/env bash
# de/session/forge-home-2 against throwaway home folders: killed at every step
# and run again, going back after an app was rebuilt, two logins at once, a full
# disk, and a settings file behind a link. Every home folder has spaces in its
# name. pacman, systemctl and the notifications are stand-ins on PATH.
#
#   safe utils/bridge/test-home.sh [SCRIPT-TO-TEST]
set -euo pipefail
shopt -s nullglob
export LC_ALL=C.UTF-8

SELF="$(readlink -f "$0")"
REPO="$(cd "$(dirname "$SELF")/../.." && pwd)"
# A user namespace, for the small disk of the last case.
[[ ${1:-} == inside ]] || exec unshare -r -m bash "$SELF" inside "${1:-$REPO/de/session/forge-home-2}"
SCRIPT="$(readlink -f "$2")"

mkdir -p "$REPO/de/target/tmp-bridge"
T="$(mktemp -d "$REPO/de/target/tmp-bridge/home.XXXXXX")"
trap 'umount -l "$T/small disk" 2>/dev/null || true; rm -rf "${T:?}"' EXIT
mkdir -p "$T/stubs" "$T/tmp" "$T/small disk"
export TMPDIR="$T/tmp"

fails=0
ok() { echo "  ok: $*"; }
bad() { echo "  FAIL: $*"; fails=$((fails + 1)); }

# ---------------------------------------------------------------- stand-ins ---
printf '#!/bin/sh\nprintf "%%s\\n" prospector ingot stockpile firebrand-daemon\n' >"$T/stubs/pacman"
printf '#!/bin/sh\nexit 0\n' >"$T/stubs/systemctl"
printf '#!/bin/sh\necho "$*" >>"$NOTIFIED"\n' >"$T/stubs/systemd-run"
printf '#!/bin/sh\nexit 0\n' >"$T/stubs/update-desktop-database"
chmod +x "$T"/stubs/*

# Commands that change something, or whose output does: the Nth one called
# pulls the plug on everything in the login's process group, before it runs or
# just after.
mkdir -p "$T/killer"
for c in tar cp mv rm ln sync cat mkdir rmdir; do
    cat >"$T/killer/$c" <<STUB
#!/bin/bash
echo . >>"\$KILL_COUNT"
n=\$(/usr/bin/wc -l <"\$KILL_COUNT")
if ((n == KILL_AT)) && [[ \$KILL_WHEN == before ]]; then kill -9 0; fi
/usr/bin/$c "\$@"
r=\$?
if ((n == KILL_AT)) && [[ \$KILL_WHEN == after ]]; then kill -9 0; fi
exit \$r
STUB
    chmod +x "$T/killer/$c"
done

# ------------------------------------------------------------- a throwaway ---
# The system: new (2.0) or old, marked by the bridge.
R="$T/the root"
mkdir -p "$R/usr/bin" "$R/var/lib/rekindle" "$R/var/lib/pacman" "$R/usr/share/applications"
: >"$R/var/lib/rekindle/bridge"
for a in prospector ingot stockpile; do : >"$R/usr/share/applications/org.forgeos.$a.desktop"; done
new() { : >"$R/usr/bin/hearth-comp"; }
old() { rm -f "$R/usr/bin/hearth-comp"; }

make_home() { # folder
    local h=$1 a n
    mkdir -p "$h/.config/forge" "$h/dot files" "$h/.local/bin" "$h/.local/share/applications" "$h/.local/share/forge-notes"
    for a in forge-browser:browser stockpile:stockpile forge-files:files; do
        n=${a%:*}
        mkdir -p "$h/.local/lib/$n"
        echo "dev $n" >"$h/.local/lib/$n/$n"
        ln -s "$h/.local/lib/$n/$n" "$h/.local/bin/$n"
        printf '[Desktop Entry]\nExec="%s/.local/lib/%s/%s"\n' "$h" "$n" "$n" \
            >"$h/.local/share/applications/org.forgeos.${a#*:}.desktop"
    done
    # The settings live elsewhere and are linked in, readable by the user only.
    printf '[dock]\npinned = [\n  "org.forgeos.browser",\n  "org.forgeos.files", # [mine]\n]\n[keys]\n"Super+[" = "x"\n' \
        >"$h/dot files/forge.toml"
    chmod 600 "$h/dot files/forge.toml"
    ln -s "../../dot files/forge.toml" "$h/.config/forge/forge.toml"
    echo "my note" >"$h/.local/share/forge-notes/note"
    echo "old cache" >"$h/.local/share/applications/mimeinfo.cache"
}

# Runs one login as the desktop does, in a process group of its own.
login() { # home, more environment...
    local h=$1
    shift
    env HOME="$h" FORGE_ROOT="$R" NOTIFIED="$h.notified" PATH="${EXTRA:+$EXTRA:}$T/stubs:/usr/bin" "$@" \
        setsid -w bash "$SCRIPT" login >>"$h.log" 2>&1
}

# Everything a person has there, without the backups and the lock.
picture() { # home
    (cd "$1" && find . -path ./forge-2-backups -prune -o ! -name '*.cache' ! -name '*.forge-new' \
        \( -type l -printf '%p -> %l\n' -o -type f -printf '%p %m ' -exec sha256sum {} \; -o -type d -printf '%p/\n' \) |
        sed "s,$1,HOME,g; s,  [./].*$,," | sort)
}
moved_over() { # home
    local h=$1
    [[ ! -e "$h/.local/lib/forge-browser" && ! -e "$h/.local/lib/stockpile" && ! -L "$h/.local/bin/forge-files" &&
        -L "$h/.config/forge/forge.toml" && $(stat -c %a "$h/dot files/forge.toml") == 600 ]] &&
        grep -q '"org.forgeos.prospector",' "$h/dot files/forge.toml" &&
        grep -q '"org.forgeos.ingot", # \[mine\]' "$h/dot files/forge.toml" &&
        compgen -G "$h/forge-2-backups/ota-*/applied" >/dev/null
}
is_as_before() { diff <(picture "$1") "$T/before" >"$T/diff"; }

new_case() { # name: sets H, a fresh home; $T/before is its picture
    H="$T/$1/my home"
    mkdir -p "$T/$1"
    make_home "$H"
    picture "$H" >"$T/before"
}

# ------------------------------------------------------------------ plainly ---
echo "== there and back"
new_case plain
new
login "$H"
moved_over "$H" && ok "moved over, spaces in HOME, linked settings still linked and 600" || { bad "apply"; tail "$H.log"; }
old
login "$H"
is_as_before "$H" && ok "back as before" || { bad "back"; head "$T/diff"; }

echo "== going back after the apps were rebuilt since the update"
new_case rebuilt
new
login "$H"
mkdir -p "$H/.local/lib/forge-files" "$H/.local/bin"
echo "built after the update" >"$H/.local/lib/forge-files/forge-files"
echo "added after the update" >"$H/.local/lib/forge-files/extra"
printf '#!/bin/sh\necho mine\n' >"$H/.local/bin/forge-files"
old
: >"$H.notified"
login "$H"
[[ $(cat "$H/.local/lib/forge-files/forge-files") == "dev forge-files" && -L "$H/.local/bin/forge-files" ]] &&
    ok "the old install is back" || bad "the old install is not back"
kept() {
    local d=("$H"/forge-2-backups/ota-*/replaced-*)
    ((${#d[@]})) && grep -rqs "$1" "${d[@]}"
}
kept "built after the update" && kept "added after the update" && kept "echo mine" &&
    ok "what was there is in the backup" || bad "what was built since is gone"
grep -q 'replaced-at-undo' "$H.notified" && ok "the notification names the folder" || bad "notification: $(cat "$H.notified")"

# ------------------------------------------------------------ pull the plug ---
# Kills the login at its Nth command for every N, logs in again, and looks.
killing() { # apply | back, before | after
    local way=$1 when=$2 n=0 wrong=() empty=()
    # A system of its own: the four run side by side.
    cp -a "$R" "$R-$way-$when"
    R="$R-$way-$when"
    new_case "kill-$way-$when-master"
    local master=$H
    new
    if [[ $way == back ]]; then login "$master"; old; fi
    while ((++n < 150)); do
        H="$T/kill-$way-$when-$n/my home"
        mkdir -p "$T/kill-$way-$when-$n"
        cp -a "$master" "$H"
        # Links point into the home they were made for.
        find "$H" -type l -lname "$master/*" -printf '%p\0%l\0' |
            while IFS= read -r -d '' l && IFS= read -r -d '' t; do ln -sfn "$H${t#"$master"}" "$l"; done
        grep -rlF "$master" "$H" 2>/dev/null | xargs -r -d '\n' sed -i "s,$master,$H,g" || true
        if [[ $way == back ]]; then
            # The backup of the master holds its paths: apply afresh here.
            rm -rf "${H:?}"
            make_home "$H"
            new
            login "$H"
            old
        fi
        : >"$T/count.$way.$when"
        EXTRA="$T/killer" login "$H" KILL_AT=$n KILL_WHEN="$when" KILL_COUNT="$T/count.$way.$when" || true
        local reached
        reached=$(wc -l <"$T/count.$way.$when")
        # Never a settings file that is empty or cut off.
        [[ -s "$H/dot files/forge.toml" && $(tail -n1 "$H/dot files/forge.toml") == '"Super+[" = "x"' ]] || empty+=("$n")
        login "$H"
        if [[ $way == apply ]]; then
            moved_over "$H" || wrong+=("$n")
            old
            login "$H"
        fi
        # Against a fresh one at the same place (files hold their own path).
        picture "$H" >"$T/got.$way.$when"
        rm -rf "${H:?}"
        make_home "$H"
        picture "$H" | diff "$T/got.$way.$when" - >"$T/diff.$way.$when" || wrong+=("$n:back")
        new
        rm -rf "${T:?}/kill-$way-$when-$n"
        ((reached >= n)) || break
    done
    ((${#empty[@]} == 0)) && ok "$way, killed $when each of $((n - 1)) steps: settings never empty" ||
        bad "$way, killed $when: settings empty or cut off at step ${empty[*]}"
    ((${#wrong[@]} == 0)) && ok "$way, killed $when each step: the next login puts it right, and back is as before" ||
        bad "$way, killed $when: wrong after step ${wrong[*]}"
}
echo "== killed at every step, then logged in again"
for way in apply back; do
    for when in before after; do killing $way $when >"$T/kill.$way.$when" & done
done
wait
cat "$T"/kill.*.*
fails=$((fails + $(cat "$T"/kill.*.* | grep -c FAIL || true)))

# ------------------------------------------------------------ two at once ---
echo "== two logins at once"
new_case twice
new
mkdir -p "$T/slow"
printf '#!/bin/sh\nsleep 1\nexec /usr/bin/tar "$@"\n' >"$T/slow/tar"
chmod +x "$T/slow/tar"
EXTRA="$T/slow" login "$H" &
EXTRA="$T/slow" login "$H" &
wait
backups=("$H"/forge-2-backups/ota-*)
moved_over "$H" && ((${#backups[@]} == 1)) && ok "one did the work, one backup" || bad "two at once: ${#backups[@]} backups"

echo "== a login that takes too long"
new_case slow
new
printf '#!/bin/sh\n[ "$1" = -tf ] && sleep 30\nexec /usr/bin/tar "$@"\n' >"$T/slow/tar"
t=$SECONDS
EXTRA="$T/slow" login "$H" FORGE_HOME_TIMEOUT=3 && ((SECONDS - t < 15)) && is_as_before "$H" &&
    ok "cut off, home as it was, the login goes on" || bad "slow: after $((SECONDS - t))s"

# -------------------------------------------------------------- full disk ---
echo "== no room"
mount -t tmpfs -o size=40m tmpfs "$T/small disk"
H="$T/small disk/my home"
make_home "$H"
head -c 6M /dev/urandom >"$H/.local/lib/forge-files/big"
picture "$H" >"$T/before"
head -c 26M /dev/zero >"$T/small disk/filler"
new
login "$H" && is_as_before "$H" && ! compgen -G "$H/forge-2-backups/ota-*" >/dev/null &&
    ok "home as it was, no half backup, login goes on" || bad "full disk"
login "$H"
[[ $(wc -l <"$H.notified") == 1 ]] && ok "told once" || bad "told $(wc -l <"$H.notified" 2>/dev/null) times"
# Room for the estimate, gone when the backup is written.
rm "$T/small disk/filler"
printf '#!/bin/sh\ncase "$1" in -cpf) head -c 1000 /dev/zero >"$2"; exit 2 ;; esac\nexec /usr/bin/tar "$@"\n' >"$T/slow/tar"
EXTRA="$T/slow" login "$H" && is_as_before "$H" && ! compgen -G "$H/forge-2-backups/ota-*" >/dev/null &&
    ok "a backup that fails is removed, home as it was" || bad "failed backup"
login "$H"
moved_over "$H" && ok "with room it is done" || bad "with room"
head -c 40M /dev/zero >"$T/small disk/filler" 2>/dev/null || true
old
login "$H" && [[ ! -e "$H/.local/lib/forge-browser" ]] && ! compgen -G "$H/forge-2-backups/ota-*/undone" >/dev/null &&
    ok "no room to go back: nothing changed, login goes on" || bad "full disk on the way back"
rm "$T/small disk/filler"
login "$H"
is_as_before "$H" && ok "with room it goes back" || { bad "back with room"; head "$T/diff"; }

echo
((fails == 0)) && echo "all passed" || echo "$fails failed"
exit $((fails > 0))
