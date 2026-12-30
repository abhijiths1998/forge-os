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
enable) [[ -e $W/refuse-\${!#} ]] && exit 1
    [[ \${!#} == getty@* ]] || ln -sfn "/usr/lib/systemd/system/\${!#}" "\$link" ;;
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
if [[ -n ${2:-} ]]; then grep "^$2:" <<<"$rows"; else echo "$rows"; fi
STUB
for s in greetd hearth-comp systemd-cat; do printf '#!/bin/sh\nexit 0\n' >"$W/bin/$s"; done
chmod +x "$W"/bin/{systemctl,getent,greetd,hearth-comp,systemd-cat}
export PATH=$W/bin:$PATH

fresh() {
    rm -rf "$R" "$W/calls" "$W"/refuse-*
    mkdir -p "$R/etc/systemd/system" "$R/etc/pam.d" "$R/etc/sddm.conf.d" "$R/usr/share/wayland-sessions"
    : >"$R/etc/pam.d/forge-greetd"; : >"$R/etc/pam.d/forge-greeter"
    : >"$R/usr/share/wayland-sessions/hearth.desktop"
    : >"$R/usr/share/wayland-sessions/gamescope-session-steam.desktop"
    ln -s /usr/lib/systemd/system/sddm.service "$R/etc/systemd/system/display-manager.service"
    mkdir -p "$R/var/lib/forge-login/greeter"
    : >"$W/calls"
}
conf=$R/etc/forge-login/greetd.toml
initial() { sed -n '/^\[initial_session\]/,$p' "$conf" | grep -E '^(command|user)' | tr '\n' ' '; }
failures() { cat "$R/var/lib/forge-login/failures" 2>/dev/null || echo none; }
watch() { sh "$here/files/watch" "$1" >/dev/null 2>&1; }
greeter_runs() { rm -f "$R/var/lib/forge-login/greeter/up"; : >"$R/var/lib/forge-login/greeter/tried"; }
comes_up() { greeter_runs; : >"$R/var/lib/forge-login/greeter/up"; }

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

# --- refusing to switch ---
fresh
rm "$R/etc/pam.d/forge-greetd"
is "without PAM files" "1 sddm" "$(forge-login enable >/dev/null 2>&1; echo $?) $(forge-login status)"
fresh
: >"$W/refuse-forge-greetd.service"
is "systemd refuses" "1 sddm" "$(forge-login enable >/dev/null 2>&1; echo $?) $(forge-login status)"

# --- the watchdog ---
fresh; forge-login enable >/dev/null
watch begin; comes_up
SERVICE_RESULT=success watch end
is "a good start" 0 "$(failures)"
watch begin; greeter_runs
SERVICE_RESULT=exit-code watch end
is "one failure" 1 "$(failures)"
watch begin
is "one is not enough" forge "$(forge-login status)"
comes_up; SERVICE_RESULT=success watch end
is "a good start forgets" 0 "$(failures)"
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
# A black screen and the power button: no `end` ever runs.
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
watch begin; comes_up; greeter_runs; SERVICE_RESULT=exit-code watch end
watch begin; greeter_runs; SERVICE_RESULT=exit-code watch end
watch begin
is "crashes after a logout count too" fallback "$(forge-login status)"

echo "$((total - fails))/$total passed"
((fails == 0))
