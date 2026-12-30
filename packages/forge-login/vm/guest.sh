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
tries() { faillock --user "$1" | grep -c ' V$'; }
# Forge's login screen again, after a fallback or for a fresh start.
ours() {
    systemctl stop forge-greetd sddm
    # The old greeter is in a session of its own, and goes a moment later.
    wait_for '! pgrep -u greeter -x hearth-comp' 30
    faillock --user asha --reset
    forge-login enable >/dev/null
    systemctl reset-failed forge-greetd 2>/dev/null
    rm -f $G/last
    sync
}
starts() { log -u forge-greetd | grep -c '^Started '; }
fell_back() {
    check "$1: SDDM is back" 'wait_for "[[ \$(forge-login status) == fallback ]] && systemctl is-active sddm" '"${2:-90}"
    systemctl is-active -q sddm || { say "INFO $1: not back; $(forge-login status)"; journalctl --since "$(cat $S/mark)" --no-pager -o short-precise | grep -vE "config: Config|kernel:" | cut -c17-220 | tail -60; }
    sleep 3
    check "$1: greetd stopped" '! systemctl is-active forge-greetd'
    journalctl --since "$(cat $S/mark)" --no-pager -o short-precise | grep -E "watchdog|check_children|forge-greetd.service|the login screen is up|state: quitting|going back" | cut -c17-200 | head -30
    say "INFO $1: greeter service started $(starts) times, failures $(cat /var/lib/forge-login/failures)"
}
# Not SIGSEGV: Rust's own handler for it survives one that was only sent.
crash() {
    pkill -ABRT -u greeter -x hearth-comp
    wait_for '! pgrep -u greeter -x hearth-comp' 15 || say "FAIL the greeter did not die"
    sleep 1
}
# The Nth login screen since the mark has a picture up.
shown() { [ "$(log -t forge-greeter | grep -c 'the login screen is up')" -ge "$1" ]; }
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
    grep -q 'vmtest.from=again' /proc/cmdline && next again
    grep -q 'vmtest.from=crash' /proc/cmdline && next crash
    grep -q 'vmtest.from=loop' /proc/cmdline && next loop
    grep -q 'vmtest.from=deadline' /proc/cmdline && next deadline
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
    before=$(tries asha)
    word wrong
    keys ret
    sleep 6
    shot wrong
    sleep 12
    shot wrong-later
    check "the wrong password was tried (faillock counted it)" '[[ $(tries asha) -gt $before ]]'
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
    log -t vmsession; log -t forge-greeter | tail -8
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
    # Autologin as SDDM had it.
    forge-login disable >/dev/null
    mkdir -p /etc/sddm.conf.d
    printf '[Autologin]\nUser=asha\nSession=hearth\n' >/etc/sddm.conf.d/autologin.conf
    forge-login enable >/dev/null
    next copied
    ;;
copied)
    check "autologin copied from SDDM" 'in_session asha'
    check "session ends (copied)" ended
    # Turned off where it was set.
    printf '[Autologin]\nUser=\n' >/etc/sddm.conf.d/autologin.conf
    next copied_off
    ;;
copied_off)
    check "turned off in SDDM: the login screen asks" up
    sleep 10
    check "and nobody is logged in" '! log -t vmsession | grep -q "SESSION user="'
    check "and the journal says why" 'journalctl -b -o cat -u forge-greetd | grep -q "no longer logs asha in"'
    rm /etc/sddm.conf.d/autologin.conf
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

    # A password that has run out.
    ours; systemctl start forge-greetd; up
    chage -d 0 asha
    mark
    word sunshine; keys ret; sleep 8; shot expired
    check "an expired password logs nobody in" '! log -t vmsession | grep -q "SESSION user=" && ! loginctl list-sessions --no-legend | grep -qw asha'
    # Where the line sends one: a text login, which asks for a new password.
    keys ctrl-alt-f3
    check "Ctrl+Alt+F3 leads to a text console" 'wait_for "grep -qx tty3 /sys/class/tty/tty0/active" 20'
    wait_for "pgrep -f agetty.*tty3" 30
    sleep 10
    word asha; keys ret; sleep 8
    word sunshine; keys ret; sleep 8; shot expired-tty
    word sunshine; keys ret; sleep 5
    word quartz9meadow41; keys ret; sleep 5
    word quartz9meadow41; keys ret; sleep 6
    check "the text login changed it" '[[ $(chage -l asha) != *"must be changed"* ]]'
    pkill -KILL -u asha; sleep 2
    keys ctrl-alt-f1; sleep 3
    mark
    keys esc; word quartz9meadow41; keys ret
    check "and the new one logs in at the login screen" 'in_session asha'
    log -t forge-greeter | tail -5
    echo asha:sunshine | chpasswd
    chage -d "$(date +%F)" asha
    wait_for "log -t vmsession | grep -q 'SESSION hearth ended'" 90

    # The lock screen, with the real PAM.
    ours; touch $S/lockshot; systemctl start forge-greetd; up
    mark
    sleep 5
    shot before-lock-login
    word sunshine; keys ret
    check "log in for the lock" 'in_session asha'
    log -t forge-greeter -u forge-greetd | tail -12
    sleep 14
    shot lock-rest
    keys backspace
    shot lock-field
    before=$(tries asha)
    word wrong; keys ret; sleep 10
    shot lock-wrong
    check "lock: the wrong password was tried" '[[ $(tries asha) -gt $before ]]'
    check "lock: it stays locked" '! grep -q unlocked /tmp/session-asha.log'
    word sunshine; keys ret
    check "lock: the right password unlocks" 'wait_for "grep -q unlocked /tmp/session-asha.log" 20'
    shot unlocked
    grep -iE "lock|pam" /tmp/session-asha.log | head
    rm $S/lockshot
    wait_for "log -t vmsession | grep -q 'SESSION hearth ended'" 100

    ;&
crash)
    # The VT keys on the login screen, where the expired line sends one.
    ours; mark; systemctl start --no-block forge-greetd; up 60
    say "INFO tty before: $(cat /sys/class/tty/tty0/active)"
    keys ctrl-alt-f3; sleep 8
    say "INFO tty after Ctrl+Alt+F3: $(cat /sys/class/tty/tty0/active)"
    log -t forge-greeter | grep -iE "VT|switch|seat|session" | tail -5
    loginctl list-sessions --no-legend
    chvt 1; sleep 3

    # Stopping it by hand says nothing against it, however soon.
    ours; for i in 1 2; do systemctl start --no-block forge-greetd; up 60; systemctl stop forge-greetd; wait_for '! pgrep -u greeter -x hearth-comp' 30; done
    check "two quick stops count as no failure" 'test "$(cat /var/lib/forge-login/failures 2>/dev/null || echo 0)" = 0'

    # A greeter that crashes after its first picture.
    ours; mark; systemctl start --no-block forge-greetd
    for i in 1 2; do wait_for "shown $i" 90; sleep 3; say "INFO crashing screen $i: $(pgrep -u greeter -x hearth-comp | tr '\n' ' ')"; crash; done
    fell_back "crash after the first frame"

    # At the first key.
    ours; mark; systemctl start --no-block forge-greetd
    kbd=$(echo /dev/input/by-path/*i8042*-event-kbd)
    for i in 1 2; do
        wait_for "shown $i" 90 || break
        sleep 3
        say "INFO screen $i waits for a key: $(pgrep -u greeter -x hearth-comp | tr '\n' ' ')"
        (head -c 24 "$kbd" >/dev/null; crash) &
        sleep 1
        keys a
        wait $!
    done
    fell_back "crash at the first key"

    # One that ends at once, again and again.
    mv /usr/bin/hearth-comp /usr/bin/hearth-comp.real
    printf '#!/bin/sh\n[ "$1" = --greeter ] && exit "$(cat /var/lib/vmtest/code)"\nexec /usr/bin/hearth-comp.real "$@"\n' >/usr/bin/hearth-comp
    chmod 755 /usr/bin/hearth-comp
    for code in 134 0; do
        echo $code >$S/code; chmod 644 $S/code
        ours; mark; systemctl start --no-block forge-greetd
        fell_back "fast loop, exit $code"
    done
    mv /usr/bin/hearth-comp.real /usr/bin/hearth-comp

    # One that hangs before it shows anything.
    [[ -e /etc/vconsole.conf ]] && mv /etc/vconsole.conf /etc/vconsole.kept
    mkfifo -m 644 /etc/vconsole.conf
    ours; mark; systemctl start --no-block forge-greetd
    fell_back "hang at start" 180
    check "hang at start: the deadline said why" 'log -t forge-greeter | grep "showed nothing"'
    rm /etc/vconsole.conf
    [[ -e /etc/vconsole.kept ]] && mv /etc/vconsole.kept /etc/vconsole.conf

    debug
    say done
    systemctl poweroff
    exit 0
    ;;
deadline)
    # A stop while the service is still getting ready.
    ours
    cp /usr/bin/forge-login /usr/bin/forge-login.real
    sed -i 's/^folders)$/folders)\n    sleep 8/' /usr/bin/forge-login
    mark; systemctl start --no-block forge-greetd; sleep 3; systemctl stop forge-greetd; sleep 5
    check "stopped while getting ready: no fallback" '[[ $(forge-login status) == forge ]] && ! systemctl is-active -q sddm'
    mv /usr/bin/forge-login.real /usr/bin/forge-login

    # greetd runs, the greeter is never started: nothing else counts that.
    cp /usr/lib/forge-login/greeter $S/greeter.real
    printf '#!/bin/sh\nexec sleep infinity\n' >/usr/lib/forge-login/greeter
    ours; mark; systemctl start --no-block forge-greetd; started=$SECONDS
    fell_back "no greeter ever" 150
    say "INFO no greeter ever: SDDM after $((SECONDS - started)) s"
    cp $S/greeter.real /usr/lib/forge-login/greeter

    # A good login screen, a long session and the screen after it are left alone.
    ours; mark; systemctl start --no-block forge-greetd; up 60
    sleep 130
    check "a login screen left waiting stays" '[[ $(forge-login status) == forge ]] && systemctl is-active -q forge-greetd'
    touch $S/long
    mark; word sunshine; keys ret
    check "log in" 'in_session asha'
    sleep 130
    check "a long session is left alone" '[[ $(forge-login status) == forge ]] && systemctl is-active -q forge-greetd'
    wait_for "log -t vmsession | grep -q 'SESSION hearth ended'" 90
    rm $S/long
    up 60; sleep 110
    check "and the login screen after it" '[[ $(forge-login status) == forge ]] && systemctl is-active -q forge-greetd'
    check "the deadline is running" 'systemctl is-active -q forge-login-deadline'
    say done
    systemctl poweroff
    exit 0
    ;;
loop)
    # "Crash at the first key" alone, again and again in one boot.
    kbd=$(echo /dev/input/by-path/*i8042*-event-kbd)
    for n in $(seq "$(sed -n 's/.*vmtest\.runs=\([0-9]*\).*/\1/p' /proc/cmdline)"); do
        ours; mark; systemctl start --no-block forge-greetd
        stuck=
        for i in 1 2; do
            wait_for "shown $i" 90 || { stuck=$i; break; }
            sleep 3
            (head -c 24 "$kbd" >/dev/null; crash) &
            sleep 1
            keys a
            wait $!
        done
        if [[ -z $stuck ]] && wait_for '[[ $(forge-login status) == fallback ]] && systemctl is-active sddm' 90; then
            say "PASS run $n: SDDM is back"
        else
            say "FAIL run $n: stuck at screen ${stuck:-none}; $(forge-login status), tty $(cat /sys/class/tty/tty0/active), failures $(cat /var/lib/forge-login/failures)"
            state
            journalctl --since "$(cat $S/mark)" --no-pager -o short-precise | grep -vE "config: Config|kernel:" | cut -c17-220 | tail -80
            ps -eo pid,ppid,user,tty,stat,wchan:24,args | grep -E "greet|hearth|sddm|Xorg|agetty|watch" 
        fi
    done
    say done
    systemctl poweroff
    exit 0
    ;;
esac
