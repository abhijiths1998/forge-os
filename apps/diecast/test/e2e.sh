#!/usr/bin/env bash
# End to end, in de/tools/shot.sh's private headless desktop with a throwaway
# home: add apps from a local site, open them in the real browser, compare the
# windows' app ids with what Diecast wrote, check the cookie is encrypted with
# a keyring key, remove them. Screenshots (light and dark) go to de/target/diecast.
#
#   flutter build linux --release && dart compile exe bin/diecast.dart -o build/diecast-cli
#   test/e2e.sh [check|shots|all]
#
# FORGE_DE: a de/ folder with hearth-comp, hearth-daemon, hearthctl and
# hearth-shell built (default: this repo's). Needs gnome-keyring, rsvg-convert
# and a browser.
set -u
APP=$(cd "$(dirname "$0")/.." && pwd)
REPO=$(cd "$APP/../.." && pwd)
SELF="$APP/test/e2e.sh"

# ---------------------------------------------------------- inside the desktop
if [[ ${1:-} == inside ]]; then
    scenario=$2 out=$3 port=$4
    site=$HOME/site
    mkdir -p "$site/mail" "$site/a b"
    cat >"$HOME/i.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512"><rect width="512" height="512" fill="#0f766e"/>
<path d="M96 160h320v200H96z M96 160l160 120 160-120" fill="none" stroke="#fff" stroke-width="28" stroke-linejoin="round"/></svg>
SVG
    for s in 32 180 192 512; do rsvg-convert -w $s -h $s "$HOME/i.svg" -o "$site/$s.png"; done
    cat >"$site/mail/index.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>Inbox - Test Mail</title>
<link rel="manifest" href="/mail/site.webmanifest"><link rel="apple-touch-icon" href="/180.png">
<link rel="icon" sizes="32x32" href="/32.png">
<script>document.cookie = 'dctest=hello; max-age=86400; path=/';</script>
<body style="font:20px sans-serif;margin:40px"><h1>Test Mail</h1><p>A local test page.</p>
HTML
    echo '{"name":"Test Mail","icons":[{"src":"/192.png","sizes":"192x192"},{"src":"/512.png","sizes":"512x512"}]}' \
        >"$site/mail/site.webmanifest"
    cp "$site/mail/index.html" "$site/a b/index.html"
    cp "$site/mail/index.html" "$site/index.html"
    python3 -I -m http.server "$port" --bind 127.0.0.1 -d "$site" >"$HOME/site.log" 2>&1 &
    echo -n e2e | gnome-keyring-daemon --unlock --components=secrets >/dev/null 2>&1
    sleep 1
    url=http://localhost:$port
    fail() { echo "FAIL: $*"; exit 1; }
    ids() { hearthctl state | sed -n 's/^ *\*\?\[[0-9]*\] ws[0-9]* \([^ ]*\) —.*/\1/p'; }
    wm() { sed -n 's/^StartupWMClass=//p' "$XDG_DATA_HOME/applications/org.forgeos.diecast.$1.desktop"; }
    seen() { # app id: waits for its window
        local i
        for ((i = 0; i < 60; i++)); do
            ids | grep -qxF -- "$1" && return 0
            sleep 0.25
        done
        return 1
    }
    cookie() { # profile folder: the first three bytes of the test cookie
        python3 -I - "$1" <<'PY'
import pathlib, sqlite3, sys
for db in pathlib.Path(sys.argv[1]).rglob("Cookies"):
    for (v,) in sqlite3.connect(db).execute("select substr(encrypted_value,1,3) from cookies where name='dctest'"):
        print(v.decode())
PY
    }
    stop_browser() { # profile folder
        local t
        t=$(readlink "$1/SingletonLock") && kill "${t##*-}" 2>/dev/null
        sleep 2
    }

    case $scenario in
    check)
        diecast add "$url/mail/" || fail add
        diecast add "$url/mail/" --name "Test Mail" || fail "second add"
        diecast list
        [[ $(diecast list | cut -f1 | tr '\n' ' ') == "test-mail test-mail-2 " ]] || fail "ids"
        data=$XDG_DATA_HOME/diecast/profiles
        for id in test-mail test-mail-2; do
            # As the launcher does it: the entry's Exec, through the compositor.
            hearthctl launch "diecast open $id" || fail launch
            seen "$(wm $id)" || fail "no window with app id $(wm $id); there are: $(ids)"
            echo "ok: $id window app id $(wm $id)"
        done
        [[ $(wm test-mail) != "$(wm test-mail-2)" ]] || fail "two apps share an app id"
        sleep 3
        hearthctl screenshot "$out/app-windows-$port.png" >/dev/null
        sleep 1
        for id in test-mail test-mail-2; do stop_browser "$data/$id"; done
        c=$(cookie "$data/test-mail")
        [[ $c == v11 ]] || fail "cookie stored as '$c', not v11"
        echo "ok: cookie encrypted with a keyring key (v11)"
        [[ $(stat -c %a "$data/test-mail") == 700 ]] || fail "profile folder mode"
        # Address shapes: the predicted app id must be the window's.
        n=0
        for path in / /a%20b/ '/x(y)!$&*+,=' '/a.b-c_d;e=f/g:h@i' '//double//slash/' '/é|^`{}[]' '/q/?x=1#y' /dot./ /tilde~ \
            "/$(printf 'long%.0s' {1..80})"; do
            n=$((n + 1))
            diecast add "$url$path" --name "u$n" >/dev/null || fail "add $path"
            diecast open "u$n" || fail "open $path"
            if seen "$(wm "u$n")"; then
                echo "ok: $path -> $(wm "u$n" | cut -c1-90)"
            else
                echo "MISMATCH: $path wrote $(wm "u$n"); windows: $(ids | tr '\n' ' ')"
                bad=1
            fi
            stop_browser "$data/u$n"
            diecast remove "u$n" --yes >/dev/null || fail "remove u$n"
        done
        [[ -z ${bad:-} ]] || fail "app id mismatches"
        # The shared profile: the browser's own, in this throwaway home.
        diecast add "$url/mail/" --name Shared --shared >/dev/null || fail "add shared"
        diecast open shared
        seen "$(wm shared)" || fail "shared: no window $(wm shared); there are: $(ids)"
        echo "ok: shared window app id $(wm shared)"
        diecast add "$url/" --name Other --shared >/dev/null
        diecast open other
        seen "$(wm other)" || fail "second shared app in a running browser: $(ids)"
        echo "ok: second shared app joins the running browser as $(wm other)"
        stop_browser "$XDG_CONFIG_HOME/BraveSoftware/Brave-Browser"
        diecast remove test-mail --yes || fail remove
        [[ ! -e $data/test-mail && ! -e $XDG_DATA_HOME/applications/org.forgeos.diecast.test-mail.desktop ]] || fail "left behind"
        diecast remove test-mail-2 --yes --keep-data >/dev/null || fail "remove keep-data"
        [[ -d $data/test-mail-2 ]] || fail "data not kept"
        diecast remove shared --yes >/dev/null && diecast remove other --yes >/dev/null || fail "remove shared"
        [[ -z $(diecast list) ]] || fail "list not empty"
        echo "PASS"
        ;;
    dock) # one app open, its icon in the dock
        diecast add "$url/mail/" >/dev/null
        sleep 2
        # The launcher, opened and closed (Super, Esc): the shell reads the
        # installed apps again, as it does for a person looking for the app.
        hearthctl test key 125 && sleep 1.5 && hearthctl test key 1 && sleep 1
        hearthctl launch "diecast open test-mail"
        seen "$(wm test-mail)" || fail window
        sleep 3
        ;;
    new)
        hearthctl launch diecast
        seen org.forgeos.diecast || fail "no Diecast window"
        sleep 2
        ;;
    found)
        hearthctl launch "diecast --new $url/mail/"
        seen org.forgeos.diecast || fail "no Diecast window"
        sleep 4
        ;;
    detail | edit | remove)
        diecast add "$url/mail/" >/dev/null
        diecast add "$url/" --name Calendar --shared >/dev/null
        mkdir -p "$XDG_DATA_HOME/diecast/profiles/test-mail"
        hearthctl launch "diecast --show test-mail"
        seen org.forgeos.diecast || fail "no Diecast window"
        sleep 3
        if [[ $scenario == edit ]]; then
            hearthctl test key 15 && sleep 0.3 && hearthctl test key 28
            sleep 1.5
        elif [[ $scenario == remove ]]; then
            # By keyboard: Open has the focus; Edit, then Remove.
            hearthctl test key 15 && sleep 0.3 && hearthctl test key 15 && sleep 0.3 && hearthctl test key 28
            sleep 1.5
        fi
        ;;
    esac
    exit 0
fi

# ---------------------------------------------------------------------- outside
DE=${FORGE_DE:-$REPO/de}
OUT=$REPO/de/target/diecast
BUNDLE=$APP/build/linux/x64/release/bundle
[[ -x $BUNDLE/diecast && -x $APP/build/diecast-cli ]] || { echo "build first (see the top of $SELF)" >&2; exit 1; }
mkdir -p "$OUT"
work=$(mktemp -d "${TMPDIR:-/tmp}/dc.XXXXXX")
trap 'rm -rf "$work"' EXIT
# Installed as the package does it.
mkdir -p "$work/bin" "$work/lib" "$work/data/applications"
cp -r "$BUNDLE/." "$work/lib/"
cp "$APP/build/diecast-cli" "$work/lib/"
ln -s "$work/lib/diecast-cli" "$work/bin/diecast"
cp "$APP/data/org.forgeos.diecast.desktop" "$work/data/applications/"
cp -r "$APP/data/icons" "$work/data/"

run() { # scenario picture mode wait
    PATH="$work/bin:$PATH" "$DE/tools/shot.sh" --out "$OUT/$2.png" "--$3" --data "$work/data" --wait 3 \
        --hook "bash '$SELF' inside $1 '$OUT' $((20000 + RANDOM % 20000))"
}

what=${1:-all}
status=0
if [[ $what == check || $what == all ]]; then
    run check check dark | grep -v '^picture:' || status=1
    [[ ${PIPESTATUS[0]} == 0 ]] || status=1
fi
if [[ $what == shots || $what == all ]]; then
    for mode in ${E2E_MODES:-dark light}; do
        for s in ${E2E_SHOTS:-new found detail edit remove dock}; do
            run "$s" "$s-$mode" "$mode" | grep -E '^(FAIL|picture)' || status=1
        done
    done
fi
exit $status
