#!/bin/bash
# forge-login and its watchdog on a stand-in system: a folder for /, and
# stand-ins for systemctl, getent, greetd and hearth-comp. Nothing of this
# computer's is changed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/forge-login-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
fails=0 total=0
is() { # what expected got
    total=$((total + 1))
    [[ $2 == "$3" ]] || { echo "FAIL: $1: expected '$2', got '$3'"; fails=$((fails + 1)); }
}

export FORGE_LOGIN_ROOT=$W/root
R=$FORGE_LOGIN_ROOT
mkdir -p "$W/bin"
ln -s "$here/files/forge-login" "$W/bin/forge-login"
cat >"$W/bin/systemctl" <<STUB
#!/bin/bash
echo "\$*" >>"$W/calls"
link=$R/etc/systemd/system/display-manager.service
case \$1 in
show) # up for a number of looks, then stopped
    if [[ \$3 == Job ]]; then
        n=\$(cat "$W/queued" 2>/dev/null || echo 0); echo \$((n - 1)) >"$W/queued"
        ((n > 0)) && echo 42
        exit 0
    fi
    [[ \$(cat "$W/queued" 2>/dev/null || echo 0) -le 0 ]] || { echo inactive; exit 0; }
    n=\$(cat "$W/looks" 2>/dev/null || echo 0); echo \$((n - 1)) >"$W/looks"
    ((n > 0)) && echo active || echo inactive ;;
enable) [[ \${!#} == getty@* ]] || ln -sfn "/usr/lib/systemd/system/\${!#}" "\$link" ;;
disable) [[ \$(basename "\$(readlink "\$link" 2>/dev/null)") != "\$2" ]] || rm -f "\$link" ;;
esac
exit 0
STUB
cat >"$W/bin/getent" <<'STUB'
#!/bin/bash
rows='asha:x:1000:1000:Asha:/home/asha:/bin/bash
ben:x:1001:1001::/home/ben:/bin/zsh
svc:x:1002:1002::/:/usr/bin/nologin
greeter:x:950:950::/:/bin/bash'
[[ ! -e ${FORGE_LOGIN_ROOT%/root}/rows ]] || rows=$(cat "${FORGE_LOGIN_ROOT%/root}/rows")
if [[ -z ${2:-} ]]; then echo "$rows"
elif [[ $2 =~ ^[0-9]+$ ]]; then awk -F: -v u="$2" '$3 == u { print; found = 1 } END { exit !found }' <<<"$rows"
else grep "^$2:" <<<"$rows"; fi
STUB
printf '#!/bin/sh\n[ -e %s/greeter-lives ]\n' "$W" >"$W/bin/pgrep"
cat >"$W/bin/loginctl" <<STUB
#!/bin/sh
[ -e "$W/session" ] || exit 0
[ \$1 = list-sessions ] && echo "c1 1000 asha seat0" || cat "$W/session"
STUB
chmod +x "$W"/bin/{pgrep,loginctl}
for s in greetd hearth-comp systemd-cat; do printf '#!/bin/sh\nexit 0\n' >"$W/bin/$s"; done
printf '#!/bin/sh\n[ ! -e %s/nobody ] || { echo "no account would be listed" >&2; exit 1; }\n' "$W" >"$W/bin/hearth-comp"
chmod +x "$W"/bin/{systemctl,getent,greetd,hearth-comp,systemd-cat}
export PATH=$W/bin:$PATH

fresh() {
    rm -rf "$R" "$W/calls" "$W/rows" "$W/nobody"
    mkdir -p "$R/usr/lib/systemd/system"
    : >"$R/usr/lib/systemd/system/sddm.service"; : >"$R/usr/lib/systemd/system/forge-greetd.service"
    mkdir -p "$R/etc/systemd/system" "$R/etc/pam.d" "$R/etc/sddm.conf.d" "$R/usr/share/wayland-sessions"
    : >"$R/etc/pam.d/forge-greetd"; : >"$R/etc/pam.d/forge-greeter"
    : >"$R/usr/share/wayland-sessions/hearth.desktop"
    : >"$R/usr/share/wayland-sessions/gamescope-session-steam.desktop"
    ln -s /usr/lib/systemd/system/sddm.service "$R/etc/systemd/system/display-manager.service"
    mkdir -p "$R/var/lib/forge-login/greeter"
    : >"$W/calls"
}
conf=$R/run/forge-login/greetd.toml
# What greetd would be given if it started now.
initial() { forge-login config 2>>"$W/said"; sed -n '/^\[initial_session\]/,$p' "$conf" | grep -E '^(command|user)' | tr '\n' ' '; }
failures() { cat "$R/var/lib/forge-login/failures" 2>/dev/null || echo none; }
watch() { sh "$here/files/watch" "$1" >/dev/null 2>&1; }
G=$R/var/lib/forge-login/greeter
# As files/greeter does it.
greeter_runs() { [[ ! -e $G/logged ]] || mv -f "$G/logged" "$G/earlier"; rm -f "$G/up" "$G/stopped"; : >"$G/tried"; }
comes_up() { greeter_runs; : >"$G/up"; }
stays_up() { comes_up; touch -d '2 minutes ago' "$G/up"; }
told() { : >"$G/stopped"; } # the greeter got the signal
logs_in() { comes_up; : >"$G/logged"; }

# --- switching and back ---
fresh
is "status before" sddm "$(forge-login status)"
forge-login enable >/dev/null
is "enabled" forge "$(forge-login status)"
is "no autologin unless set" "" "$(initial)"
is "one vt" 'vt = 1' "$(grep '^vt' "$conf")"
is "nothing was started or stopped" "" "$(grep -E '^(start|stop|restart)' "$W/calls")"
is "a folder each, for people only" "1000 1001" "$(ls "$R/var/lib/forge-login/users" | tr '\n' ' ' | sed 's/ $//')"
is "greeter may read, no one else" 2750 "$(stat -c %a "$R/var/lib/forge-login/users/1000")"
forge-login enable >/dev/null
is "enable twice keeps what to go back to" sddm.service "$(cat "$R/var/lib/forge-login/previous")"
forge-login disable >/dev/null
is "disabled" sddm "$(forge-login status)"

# --- autologin, as SDDM had it ---
fresh
printf '[Autologin]\nUser=ben\nSession=gamescope-session-steam\n' >"$R/etc/sddm.conf.d/10.conf"
printf '[Autologin]\nUser=asha\n[General]\nUser=no\n' >"$R/etc/sddm.conf"
forge-login enable >/dev/null
is "the later file wins" 'command = "/usr/bin/hearth-comp --run-session gamescope-session-steam.desktop" user = "asha" ' "$(initial)"
forge-login autologin off
is "autologin off" "" "$(initial)"
forge-login autologin asha forgede
is "the old session name" 'command = "/usr/bin/hearth-comp --run-session hearth.desktop" user = "asha" ' "$(initial)"
is "no such person" 1 "$(forge-login autologin root 2>/dev/null; echo $?)"
is "no such session" 1 "$(forge-login autologin asha '../../x' 2>/dev/null; echo $?)"
fresh
printf '[Autologin]\nUser=asha"\nevil\nSession=hearth"; rm\n' >"$R/etc/sddm.conf"
forge-login enable >/dev/null
is "a strange name sets no autologin" "" "$(initial)"

# --- a copied autologin only as long as SDDM has it ---
asha='command = "/usr/bin/hearth-comp --run-session hearth.desktop" user = "asha" '
sddm=$R/etc/sddm.conf
copied() { fresh; printf '[Autologin]\nUser=asha\n' >"$sddm"; forge-login enable >/dev/null; }
copied
is "copied from SDDM" "$asha" "$(initial)"
printf '[Autologin]\nUser=\n' >"$sddm"
is "turned off in SDDM" "" "$(initial)"
printf '[Autologin]\nUser=asha\n' >"$sddm"
is "and gone for good" "" "$(initial)"
is "it is said" 1 "$(grep -c 'no longer logs asha in' "$W/said")"
copied; rm "$sddm"
is "SDDM's configuration gone" "" "$(initial)"
copied; printf '[Autologin]\nUser=ben\n' >"$sddm"
is "someone else named: not them either" "" "$(initial)"
copied; printf '[Autologin]\nUser=\n' >"$R/etc/sddm.conf.d/zz.conf.bak"; rm "$sddm"
printf '[Autologin]\nUser=asha\n' >"$R/etc/sddm.conf.d/10.conf"
is "a file of any name in SDDM's folder counts" "" "$(initial)"
copied; mkdir "$R/etc/sddm.conf.d/unreadable"
is "cannot be read: ask" "" "$(initial)"
rmdir "$R/etc/sddm.conf.d/unreadable"
is "read again: as before" "$asha" "$(initial)"
copied; echo gdm.service >"$R/var/lib/forge-login/previous"
is "SDDM no longer what is behind" "" "$(initial)"
copied; printf '[Autologin]\nUser=asha\nSession=gamescope-session-steam\n' >"$sddm"
is "SDDM's session of today" 'command = "/usr/bin/hearth-comp --run-session gamescope-session-steam.desktop" user = "asha" ' "$(initial)"
copied; forge-login autologin asha; rm "$sddm"
is "one set here is its own" "$asha" "$(initial)"
forge-login autologin off
is "until turned off" "" "$(initial)"
copied; rm "$conf" 2>/dev/null; watch begin
is "made before greetd starts" "$asha" "$(sed -n '/^\[initial_session\]/,$p' "$conf" | grep -E '^(command|user)' | tr '\n' ' ')"
printf '[Autologin]\nUser=\n' >"$sddm"; watch begin
is "and afresh each time" 0 "$(grep -c initial_session "$conf")"
fresh
ln -sfn /usr/lib/systemd/system/gdm.service "$R/etc/systemd/system/display-manager.service"
printf '[Autologin]\nUser=asha\n' >"$sddm"
forge-login enable >/dev/null
is "not copied when SDDM was not in use" "" "$(initial)"

# --- refusing to switch ---
fresh
rm "$R/etc/pam.d/forge-greetd"
is "without PAM files" "1 sddm" "$(forge-login enable >/dev/null 2>&1; echo $?) $(forge-login status)"
fresh
ln -sfn /dev/null "$R/usr/lib/systemd/system/forge-greetd.service"
is "a masked unit is not chosen" "1 sddm" "$(forge-login enable >/dev/null 2>&1; echo $?) $(forge-login status)"

# --- nobody to list ---
fresh
: >"$W/nobody"
is "enable says why" "1 sddm Hearth cannot be the login screen: no account would be listed" \
    "$(out=$(forge-login enable 2>&1); echo "$? $(forge-login status) ${out#forge-login: }")"

# --- another login screen is left alone ---
fresh
ln -sfn /usr/lib/systemd/system/gdm.service "$R/etc/systemd/system/display-manager.service"
forge-login disable >/dev/null
is "disable, never enabled" "other " "$(forge-login status) $(cat "$W/calls")"
forge-login fallback >/dev/null
is "fallback does not replace it" "other start --no-block gdm.service" "$(forge-login status) $(cat "$W/calls")"
fresh; forge-login enable >/dev/null; forge-login fallback
ln -sfn /usr/lib/systemd/system/gdm.service "$R/etc/systemd/system/display-manager.service"
: >"$W/calls"; forge-login disable >/dev/null
is "disable after fallback and then gdm" "other " "$(forge-login status) $(cat "$W/calls")"

# --- folders follow the account ---
fresh; forge-login folders
: >"$R/var/lib/forge-login/users/1000/prefs.json"
: >"$R/var/lib/forge-login/users/1001/prefs.json"
printf '%s\n' 'asha:x:1000:1000:Asha:/home/asha:/bin/bash' 'cyn:x:1001:1001::/home/cyn:/bin/zsh' \
    'hom:x:60100:60100::/home/hom:' 'svc:x:1002:1002::/:/usr/bin/false' >"$W/rows"
forge-login folders
is "the same account keeps it" yes "$([[ -e $R/var/lib/forge-login/users/1000/prefs.json ]] && echo yes)"
is "a new account with the number does not" no "$([[ -e $R/var/lib/forge-login/users/1001/prefs.json ]] && echo yes || echo no)"
is "homed and empty-shell accounts have one" "1000 1001 60100" "$(ls "$R/var/lib/forge-login/users" | tr '\n' ' ' | sed 's/ $//')"
printf '%s\n' 'asha:x:1000:1000:Asha:/home/asha:/bin/bash' >"$W/rows"
forge-login folders
is "gone accounts' folders go" "1000" "$(ls "$R/var/lib/forge-login/users" | tr '\n' ' ' | sed 's/ $//')"

# --- cut short after any command ---
# The script is killed before its Nth command, for every N: the display
# manager is a unit that exists, and ours never without being able to start.
cat >"$W/cut" <<'CUT'
if [[ $0 == */forge-login && -n ${CUT_AT:-} ]]; then
    n=0
    set -T
    trap 'n=$((n + 1)); if ((n >= CUT_AT)); then : >"$CUT_MARK"; kill -9 $$; fi' DEBUG
fi
CUT
starts_something() {
    local t
    t=$(readlink "$R/etc/systemd/system/display-manager.service") || return 1
    [[ -f $R$t ]] || return 1
    # (Its configuration is made at each start.)
    [[ $t != */forge-greetd.service ]] ||
        { [[ ! -e $R/var/lib/forge-login/fallback ]] && forge-login config 2>/dev/null && [[ -f $conf ]]; }
}
for how in enable disable fallback; do
    bad="" n=0
    while ((n < 600)); do
        n=$((n + 1))
        fresh
        [[ $how == enable ]] || forge-login enable >/dev/null
        rm -f "$W/cut-done"
        { CUT_AT=$n CUT_MARK=$W/cut-done BASH_ENV=$W/cut forge-login "$how" >/dev/null 2>&1; } 2>/dev/null
        starts_something || bad+=" $n"
        # And running it again finishes the job.
        forge-login "$how" >/dev/null 2>&1
        starts_something || bad+=" $n-again"
        [[ -e $W/cut-done ]] || break
    done
    is "$how cut short anywhere" "" "$bad"
    is "$how was really cut, more than ten places" yes "$( ((n > 10 && n < 600)) && echo yes || echo "$n")"
done
fresh; forge-login enable >/dev/null
is "never disables the old one first" "" "$(grep '^disable' "$W/calls")"
forge-login autologin asha; forge-login enable >/dev/null
is "enable again keeps autologin" 'command = "/usr/bin/hearth-comp --run-session hearth.desktop" user = "asha" ' "$(initial)"
is "and what to go back to" sddm.service "$(cat "$R/var/lib/forge-login/previous")"

# --- the watchdog ---
fresh; forge-login enable >/dev/null
watch begin; stays_up; told
SERVICE_RESULT=success watch end
is "a good start" 0 "$(failures)"
watch begin; greeter_runs
SERVICE_RESULT=exit-code watch end
is "one failure" 1 "$(failures)"
watch begin
is "one is not enough" forge "$(forge-login status)"
logs_in; SERVICE_RESULT=success watch end
is "a login forgets" 0 "$(failures)"
# Twice: greetd dies each time before a frame.
watch begin; greeter_runs; SERVICE_RESULT=exit-code watch end
watch begin; greeter_runs; SERVICE_RESULT=exit-code watch end
: >"$W/calls"
watch begin
is "the third start is refused" 1 "$?"
is "SDDM after two" fallback "$(forge-login status)"
is "and started at once" "start --no-block sddm.service" "$(grep '^start' "$W/calls")"
is "SDDM is the display manager" /usr/lib/systemd/system/sddm.service "$(readlink "$R/etc/systemd/system/display-manager.service")"
forge-login enable >/dev/null
is "enable tries again" "forge none" "$(forge-login status) $(failures)"
# A picture, then a crash: it counts all the same, however long it was up.
# greetd says "success" when its greeter crashes.
for how in comes_up stays_up; do
    for result in success exit-code; do
        fresh; forge-login enable >/dev/null
        for i in 1 2; do watch begin; $how; SERVICE_RESULT=$result watch end; done
        watch begin
        is "crashes after a picture ($how, $result)" fallback "$(forge-login status)"
    done
done
# A screen that was up when the power went says nothing.
fresh; forge-login enable >/dev/null
for i in 1 2 3; do watch begin; comes_up; done
watch begin
is "power cuts at the login screen" "forge 0" "$(forge-login status) $(failures | sed 's/none/0/')"
# A picture and a clean stop at once says nothing either way.
fresh; forge-login enable >/dev/null
watch begin; greeter_runs; SERVICE_RESULT=exit-code watch end
watch begin; comes_up; told; SERVICE_RESULT=success watch end
is "a moment's picture does not forget" 1 "$(failures)"
# A login, then after logout the greeter crashes once: one, not two.
watch begin; logs_in; greeter_runs; SERVICE_RESULT=exit-code watch end
is "a login before the crash forgets the old ones" 1 "$(failures)"
# A black screen and the power button: no `end` ever runs.
fresh; forge-login enable >/dev/null
watch begin; greeter_runs
watch begin; greeter_runs
is "one power cut counted" 1 "$(failures)"
watch begin
is "two power cuts: SDDM" fallback "$(forge-login status)"
# greetd cannot even start the greeter.
fresh; forge-login enable >/dev/null
for i in 1 2; do watch begin; SERVICE_RESULT=exit-code watch end; done
watch begin
is "greetd failing alone counts" fallback "$(forge-login status)"
# Autologin: a day's session with no greeter is not a failure.
fresh; forge-login enable >/dev/null
for i in 1 2 3; do watch begin; SERVICE_RESULT=success watch end; done
is "autologin boots count nothing" "forge none" "$(forge-login status) $(failures)"
# A greeter that worked, then crashes twice after a logout.
watch begin; logs_in; greeter_runs; SERVICE_RESULT=exit-code watch end
watch begin; greeter_runs; SERVICE_RESULT=exit-code watch end
watch begin
is "crashes after a logout count too" fallback "$(forge-login status)"

# --- stopped while still getting ready ---
fresh; forge-login enable >/dev/null
printf '#!/bin/sh\nkill -TERM $PPID\n' >"$W/bin/timeout"; chmod +x "$W/bin/timeout"
watch begin
is "a stop during begin is not a failed start" 0 "$?"
rm "$W/bin/timeout"

# --- the deadline, whatever kept the login screen away ---
look() { # how many looks: what the login screen is afterwards
    echo "$1" >"$W/looks"
    : >"$W/calls"
    FORGE_LOGIN_TICK=0 FORGE_LOGIN_TICKS=3 watch deadline
    forge-login status
}
arm() { fresh; rm -f "$W/session" "$W/greeter-lives"; forge-login enable >/dev/null; }
arm
is "not yet" forge "$(look 2)"
arm
is "no greeter was ever started" fallback "$(look 9)"
is "greetd is stopped, then SDDM started" "stop forge-greetd.service|start --no-block sddm.service|" \
    "$(grep -E '^(start|stop)' "$W/calls" | tr '\n' '|')"
arm; echo 5 >"$W/queued"
is "still queued at first, then never a greeter" fallback "$(look 9)"
rm -f "$W/queued"
arm; comes_up; : >"$W/greeter-lives"
is "a picture and its greeter" forge "$(look 9)"
arm; comes_up
is "a picture whose greeter is gone" fallback "$(look 9)"
arm; printf 'Class=user\nSeat=seat0\nState=active\n' >"$W/session"
is "somebody logged in" forge "$(look 9)"
arm; printf 'Class=user\nSeat=seat0\nState=closing\n' >"$W/session"
is "a session on its way out" fallback "$(look 9)"
arm; printf 'Class=greeter\nSeat=seat0\nState=active\n' >"$W/session"
is "another greeter's session" fallback "$(look 9)"
arm; mkdir -p "$R/sys/class/drm/card0-DP-1"; echo disconnected >"$R/sys/class/drm/card0-DP-1/status"
is "no screen plugged in" forge "$(look 9)"

# --- a state folder that takes nothing ---
fresh; forge-login enable >/dev/null
chmod 555 "$R/var/lib/forge-login"; : >"$W/calls"
forge-login fallback >/dev/null 2>&1
chmod 755 "$R/var/lib/forge-login"
is "SDDM starts though the fallback cannot be noted" "start --no-block sddm.service" "$(grep '^start' "$W/calls")"

# --- the count, when /var takes nothing ---
fresh; forge-login enable >/dev/null
S=$R/var/lib/forge-login
echo 0 >"$S/failures"; chmod 444 "$S/failures"; chmod 555 "$S"
for i in 1 2; do watch begin; greeter_runs; SERVICE_RESULT=exit-code watch end; done
is "counted in /run" 2 "$(cat "$R/run/forge-login/failures")"
watch begin
chmod 755 "$S"; chmod 644 "$S/failures"
is "and SDDM after two" "start --no-block sddm.service" "$(grep '^start' "$W/calls" | tail -1)"

# --- a shutdown while the next login screen is only just starting ---
fresh; forge-login enable >/dev/null
printf '#!/bin/sh\n[ "$1" != is-system-running ] || echo stopping\n' >"$W/bin/sys2"; chmod +x "$W/bin/sys2"
mv "$W/bin/systemctl" "$W/bin/systemctl.all"; cp "$W/bin/sys2" "$W/bin/systemctl"
for i in 1 2 3; do watch begin; greeter_runs; told; SERVICE_RESULT=success watch end; done
is "restarting right after a logout is not a failure" 0 "$(failures | sed 's/none/0/')"
watch begin; greeter_runs; touch -d '20 seconds ago' "$G/tried"; told; SERVICE_RESULT=success watch end
is "a black screen and the power button still is" 1 "$(failures)"
mv "$W/bin/systemctl.all" "$W/bin/systemctl"

# --- root writes nothing where the greeter could put a link ---
fresh; forge-login enable >/dev/null
printf '#!/bin/sh\n[ "$1" != is-system-running ] || echo stopping\n' >"$W/bin/sys2"
mv "$W/bin/systemctl" "$W/bin/systemctl.all"; mv "$W/bin/sys2" "$W/bin/systemctl"; chmod +x "$W/bin/systemctl"
echo keep >"$W/victim"
watch begin; comes_up; ln -s "$W/victim" "$G/stopped"; : >"$G/logged"
SERVICE_RESULT=success watch end
is "no file is emptied through a link" keep "$(cat "$W/victim")"
mv "$W/bin/systemctl.all" "$W/bin/systemctl"

echo "$((total - fails))/$total passed"
((fails == 0))
