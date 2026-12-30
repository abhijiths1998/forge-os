#!/bin/bash
# Runs in the test machine as root (vmtest.service). One boot, one phase. The
# host types and takes pictures when asked on the serial line (vm/run.sh).
exec >/dev/ttyS0 2>&1
set -u
S=/var/lib/vmtest
mkdir -p $S
phase=$(cat $S/phase 2>/dev/null || echo setup)
say() { echo "VMTEST $*"; }
keys() { echo "VMKEY $*"; sleep $((2 + $# / 8)); }
word() { local i; local out=(); for ((i = 0; i < ${#1}; i++)); do out+=("${1:i:1}"); done; keys "${out[@]}"; }
shot() { sleep 2; echo "VMSHOT $1"; sleep 2; }
check() { if eval "$2" >/dev/null 2>&1; then say "PASS $1"; else say "FAIL $1"; fi; }
wait_for() { local i; for ((i = 0; i < ${2:-60}; i++)); do eval "$1" >/dev/null 2>&1 && return 0; sleep 1; done; return 1; }
G=/var/lib/forge-login/greeter
up() { wait_for "test -e $G/up && pgrep -u greeter -x hearth-comp" "${1:-90}" || return 1; sleep 3; }
mark() { date '+%F %T' >$S/mark; }
log() { journalctl --since "$(cat $S/mark)" --no-pager -o cat "$@"; }
in_session() { wait_for "log -t vmsession | grep -q 'SESSION user=$1 '" 45; }
ended() { wait_for "log -t vmsession | grep -q 'SESSION hearth ended'" 45; }
debug() {
    echo "--- greeter log"; journalctl -b --no-pager -o cat -t forge-greeter | tail -25
    echo "--- forge-greetd"; journalctl -b --no-pager -o cat -u forge-greetd | head -40
    echo "--- greetd and pam"; journalctl -b --no-pager -o cat | grep -iE "greetd|pam_|forge|greeter|hearth" | head -50
    echo "--- session"; journalctl -b --no-pager -o cat -t vmsession | tail -10
}
state() {
    echo "--- link: $(readlink /etc/systemd/system/display-manager.service)"
    systemctl list-units --no-legend --all 'sddm*' 'forge-greetd*' 'display-manager*'
    loginctl list-sessions --no-legend
    pgrep -a 'sddm|greetd|hearth|Xorg|weston'
    ls -l $G /var/lib/forge-login
    debug
}
next() { echo "$1" >$S/phase; sync; say "phase $1"; systemctl reboot; exit 0; }

say "boot: phase $phase, login screen: $(forge-login status)"
mark
case $phase in
setup)
    useradd -m -c Asha asha && echo asha:sunshine | chpasswd
    useradd -m -c Ben ben && echo ben:moonlight | chpasswd
    check "installing alone switches nothing" '[[ $(forge-login status) == sddm ]]'
    check "enable" 'forge-login enable'
    check "status after enable" '[[ $(forge-login status) == forge ]]'
    next login
    ;;
login)
    check "greeter is up after a restart" up
    state
    shot greeter
    ticks() { awk '{print $14 + $15}' /proc/$(pgrep -u greeter -x hearth-comp)/stat; }
    a=$(ticks); sleep 10; b=$(ticks)
    say "INFO at rest the greeter used $((b - a)) hundredths of a second of processor in 10 s"
    shot greeter-rest
    check "greeter runs as greeter, under logind, type wayland" 'loginctl list-sessions --no-legend | while read -r id rest; do loginctl show-session $id -p Name -p Type -p Class | tr "\n" " "; echo; done | grep "Name=greeter" | grep Type=wayland'
    check "greeter starts no program" '[[ -z $(pgrep -P $(pgrep -u greeter -x hearth-comp)) ]]'
    check "greeter has no socket" '[[ -z $(ss -xlpH | grep hearth-comp) ]]'
    check "greeter is not dumpable" '[[ $(stat -c %U /proc/$(pgrep -u greeter -x hearth-comp)/environ) == root ]]'
    word wrong
    keys ret
    sleep 4
    shot wrong
    check "wrong password logs nobody in" '! log -t vmsession | grep -q SESSION && ! loginctl list-sessions --no-legend | grep -qw asha'
    mark
    word sunshine
    keys ret
    check "right password starts a session" 'in_session asha'
    check "it is a wayland user session" 'wait_for "log -t vmsession | grep -q \"SESSION logind.*Type=wayland.*\"" 20 && log -t vmsession | grep "SESSION logind" | grep Class=user | grep Active=yes'
    log -t vmsession
    sleep 4
    shot session
    check "her look is copied, for the greeter to read" '[[ $(stat -c "%U:%G %a" /var/lib/forge-login/users/1000/prefs.json) == asha:greeter\ 640 ]]'
    check "session ends" ended
    mark
    check "the greeter comes back after logout" up
    shot greeter-again
    sleep 2
    mark
    for i in 1 2 3; do word wrong; keys ret; sleep 6; done
    say "INFO failures counted: $(faillock --user asha | grep -c ' V$')"
    word sunshine; keys ret; sleep 8
    shot faillock
    check "faillock holds after three" '! log -t vmsession | grep -q "SESSION user=" && ! loginctl list-sessions --no-legend | grep -qw asha'
    faillock --user asha --reset
    # Two people: up to Ben (Shift+Tab to the row, Right, Enter).
    keys esc
    keys shift-tab
    keys right
    keys ret
    shot ben
    mark
    word moonlight
    keys ret
    check "the second person logs in" 'in_session ben'
    check "session ends (ben)" ended
    check "greeter back" up
    check "autologin set" 'forge-login autologin asha'
    next autologin
    ;;
autologin)
    check "autologin starts her session with no typing" 'in_session asha'
    check "autologin is a wayland session too" 'wait_for "log -t vmsession | grep \"SESSION logind\" | grep -q Type=wayland" 20'
    check "session ends (autologin)" ended
    check "then the greeter" up
    check "autologin counted no failure" '[[ $(cat /var/lib/forge-login/failures 2>/dev/null || echo 0) == 0 ]]'
    forge-login autologin off
    # A greeter that dies before it shows anything.
    mv /usr/bin/hearth-comp /usr/bin/hearth-comp.real
    printf '#!/bin/sh\n[ "$1" = --greeter ] && exit 134\nexec /usr/bin/hearth-comp.real "$@"\n' >/usr/bin/hearth-comp
    chmod 755 /usr/bin/hearth-comp
    next broken
    ;;
broken)
    check "after two failures SDDM" 'wait_for "[[ \$(forge-login status) == fallback ]]" 90'
    check "SDDM runs" 'wait_for "systemctl is-active sddm" 60'
    check "greetd stopped" '! systemctl is-active forge-greetd'
    sleep 8
    shot fallback
    mv /usr/bin/hearth-comp.real /usr/bin/hearth-comp
    next after
    ;;
after)
    check "SDDM on the next start too" 'wait_for "systemctl is-active sddm" 60'
    check "enable again" 'forge-login enable && [[ $(forge-login status) == forge ]]'
    check "disable by hand" 'forge-login disable && [[ $(forge-login status) == sddm ]]'
    check "enable once more" 'forge-login enable'
    next again
    ;;
again)
    check "greeter works again after a fallback" up
    shot final
    debug
    say done
    systemctl poweroff
    exit 0
    ;;
esac
