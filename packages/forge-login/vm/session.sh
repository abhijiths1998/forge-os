#!/bin/sh
# The test machine's "Forge": says on the serial line what kind of session it
# was given, copies its look for the login screen, draws Hearth for a while and
# logs out.
say() { echo "SESSION $*" | systemd-cat -t vmsession; }
say "user=$(id -un) type=$XDG_SESSION_TYPE desktop=${XDG_CURRENT_DESKTOP:-} id=${XDG_SESSION_ID:-}"
say "logind $(loginctl show-session "$XDG_SESSION_ID" -p Type -p Class -p Active -p State -p Seat 2>&1 | tr '\n' ' ')"
hearth-comp --publish-login 2>&1 | systemd-cat -t vmsession
say "published $(ls -l "/var/lib/forge-login/users/$(id -u)" 2>&1 | tr '\n' ' ')"
timeout 12 hearth-comp >/tmp/session-$(id -un).log 2>&1
say "hearth ended $? $(grep -c 'screen\|output' /tmp/session-$(id -un).log)"
