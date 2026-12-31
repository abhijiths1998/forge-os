#!/usr/bin/env bash
# XDG autostart in a Hearth session: what hearth-session.target would start,
# read from systemd in a private unit directory. Nothing is started.
# Usage: de/session/test_autostart.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -r "$t"' EXIT
mkdir "$t/units" "$t/gen" "$t/early" "$t/late" "$t/run" "$t/home" "$t/bin"
mkdir -p "$t/cfg/autostart"
gen=/usr/lib/systemd/user-generators/systemd-xdg-autostart-generator
cond=/usr/lib/systemd/systemd-xdg-autostart-condition

# Entries for this desktop, another one and any; Forge's own two.
entry() { printf '[Desktop Entry]\nType=Application\nName=%s\nExec=/bin/true\n%b' "$1" "$2" >"$t/cfg/autostart/$1.desktop"; }
entry any ''
entry ours 'OnlyShowIn=Forge;\n'
entry gnome 'OnlyShowIn=GNOME;Unity;\n'
entry notus 'NotShowIn=Forge;\n'
# pamac's notifier, as its package ships it.
entry pamac-tray 'NotShowIn=KDE;GNOME;\n'
cp "$here"/../../apps/{daymark/data/org.forgeos.daymark,firesteel/data/org.forgeos.firesteel}-autostart.desktop "$t/cfg/autostart/"
printf '#!/bin/sh\n' | tee "$t/bin/daymark" >"$t/bin/firesteel"
chmod +x "$t/bin/daymark" "$t/bin/firesteel"
env -i PATH="$t/bin:/usr/bin" HOME="$t/home" XDG_CONFIG_HOME="$t/home" XDG_CONFIG_DIRS="$t/cfg" "$gen" "$t/gen" "$t/early" "$t/late"

fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

cp "$here"/systemd/* "$t/units/"
# The drop-in, under the name install.sh gives it.
off='app-pamac\x2dtray@autostart.service'
mkdir "$t/units/$off.d"
cp "$here"/autostart-off/pamac-tray.conf "$t/units/$off.d/50-forge.conf"
cp /usr/lib/systemd/user/{graphical-session,graphical-session-pre,xdg-desktop-autostart,basic,sockets,timers,paths,shutdown}.target "$t/units/"
# What the session would do on starting its target, in order.
plan=$(env -i PATH=/usr/bin HOME="$t/home" XDG_CONFIG_HOME="$t/home" XDG_RUNTIME_DIR="$t/run" \
    SYSTEMD_UNIT_PATH="$t/units:$t/late" SYSTEMD_GENERATOR_PATH=/nonexistent \
    /usr/lib/systemd/systemd --user --test --unit=hearth-session.target 2>&1 || true)
job() { grep -qF -- "Action: $1 -> start" <<<"$plan"; }
for u in graphical-session.target xdg-desktop-autostart.target app-any@autostart.service app-ours@autostart.service \
    'app-org.forgeos.daymark\x2dautostart@autostart.service' 'app-org.forgeos.firesteel\x2dautostart@autostart.service'; do
    check "starts $u" 'job "$u"'
done

# OnlyShowIn and NotShowIn are checked as each unit starts.
runs() {
    local args
    args=$(sed -n 's/^ExecCondition=.*systemd-xdg-autostart-condition //p' "$t/late/app-$1@autostart.service")
    [ -z "$args" ] || eval "XDG_CURRENT_DESKTOP=Forge $cond $args"
}
check "session says it is Forge" 'grep -q "^export XDG_CURRENT_DESKTOP=Forge$" "$here/hearth-session"'
check "systemd is told before the target starts" \
    'grep -q "^startup=.*import-environment[^;]*XDG_CURRENT_DESKTOP.*start \$ours\"$" "$here/hearth-session"'
check "an entry for any desktop runs" 'runs any'
check "an entry for Forge runs" 'runs ours'
check "GNOME's stays out" '! runs gnome'
check "one that excludes Forge stays out" '! runs notus'
# pamac's update notifier stays out of Forge, and only out of Forge.
# awk, not grep -q in a pipe: that would end it early under pipefail.
off_if() { [ "$(UNIT="→ Unit $off:" awk '/→ /{in_it=index($0,ENVIRON["UNIT"])>0} in_it && /ConditionEnvironment: !XDG_CURRENT_DESKTOP=Forge/{n++} END{print n+0}' <<<"$plan")" = 1 ]; }
check "pamac's notifier is held back in a Forge session" off_if
holds() { env -i XDG_CURRENT_DESKTOP="$1" systemd-analyze condition "$(grep '^Condition' "$here/autostart-off/pamac-tray.conf")" >/dev/null 2>&1; }
check "so it does not start in Forge, and does elsewhere" '! holds Forge && holds Budgie'
check "install.sh ships it under the unit's name" \
    "grep -qF 'lib/systemd/user/app-pamac\\\\x2dtray@autostart.service.d/50-forge.conf' \"\$here/../tools/install.sh\""
# Ending the session ends them: graphical-session.target goes with it.
check "stops with the session" \
    'grep -qx "PartOf=hearth-session.target" "$t/units/hearth-autostart.target" && grep -qx "BindsTo=graphical-session.target" "$t/units/hearth-autostart.target"'
exit "$fail"
