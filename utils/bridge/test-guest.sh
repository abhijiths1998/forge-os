#!/bin/bash
# Runs inside test.sh's virtual machine at every start. The step it is on is in
# /var/log/vmtest, which going back does not turn back. It is never run on a
# real computer.
exec >/dev/ttyS0 2>&1
export HOME=/root
D=/var/log/vmtest
F=/srv/forge
H=/home/tester
say() { echo "VMTEST $*"; }
fail() {
    say "FAIL $*"
    say "state: $(cat /var/lib/rekindle/state.json 2>/dev/null)"
    tail -15 $D/cmd.log 2>/dev/null
    tail -20 /var/log/rekindle.log 2>/dev/null
    sync
    systemctl poweroff
    exit 0
}
[ "$(systemd-detect-virt)" = kvm ] || [ "$(systemd-detect-virt)" = qemu ] || exit 1
sub=$(findmnt -nvo FSROOT /)
[ "$sub" != /@rekindle-before ] || exit 0
sleep 8
step=$(cat $D/step 2>/dev/null || echo bridge)
say "up: root $sub step $step"
next() { echo "$1" >$D/step; sync; }
json() { rekindle --json "$@"; }
ok() { say "OK $*"; }
run() { "$@" >$D/cmd.log 2>&1; }
as_tester() { runuser -u tester -- env HOME=$H PATH=/usr/bin "$@"; }
# The bytes and mode of every file that forgede packs.
sums() {
    (cd / && while read -r f; do
        stat -c '%n %a %s' "$f"
        if [ -L "$f" ]; then readlink "$f"; else sha256sum <"$f"; fi
    done <$F/de/target/bridge/pkgs/files) 2>&1
}
# Starts the desktop's session target in tester's own systemd (which lingers),
# and says which game daemons run then.
daemons() { # target
    systemctl --user -M tester@ start "$1" >$D/cmd.log 2>&1
    sleep 8
    old=no new=no
    ! pgrep -u tester -f '\.local/bin/forge-gamed' >/dev/null || old=yes
    ! pgrep -u tester -f '^/usr/bin/(firebrand-daemon|forge-gamed)' >/dev/null || new=yes
    say "$1: old game daemon $old, firebrand-daemon $new"
}
update() { # apply arguments
    # Says something while it works, or the harness thinks the machine hangs;
    # what takes too long is stopped and reported by the step.
    (while sleep 30; do say "waiting: $(json status | grep -o '"step":"[^"]*"')"; done) &
    beat=$!
    run timeout 600 rekindle --json check || fail "check: $(json status)"
    run timeout 900 rekindle --json download || fail "download: $(json status)"
    run timeout 900 rekindle --json apply "$@" || fail "apply"
    kill $beat
}
# The home step ran on 2.0 and going back put everything back by itself.
home_back() { # who says
    # forge-home-back.service did it when tester's systemd started.
    for i in $(seq 30); do
        [ "$(ls -d $H/forge-2-backups/ota-*/ 2>/dev/null | wc -l)" = "$(ls $H/forge-2-backups/ota-*/undone 2>/dev/null | wc -l)" ] && break
        sleep 2
    done
    ls $H/forge-2-backups/ota-*/undone >$D/cmd.log 2>&1 || fail "$1: home was not put back by itself"
    diff -r --no-dereference -x forge-2-backups -x '*.cache' $D/home.was $H 2>&1 | grep -v "^Only in $H" >$D/cmd.log &&
        fail "$1: home is not as before"
    [ ! -L $H/.config/systemd/user/graphical-session.target.wants/firebrand-daemon.service ] || fail "$1: firebrand's link stayed"
    daemons forgede-session.target
    [ $old = yes ] && [ $new = no ] || fail "$1: game daemons after going back"
    systemctl --user -M tester@ stop forgede-session.target forge-gamed.service
    ok "$1: the home folder as before, the old game daemon runs again, alone"
}
old_system() {
    pacman -Q | grep -v '^$' >$D/packages.now
    diff $D/packages.old $D/packages.now >$D/cmd.log || fail "$1: not the old packages"
    sums >$D/sums.now
    diff $D/sums.old $D/sums.now >$D/cmd.log || fail "$1: not the old desktop's files"
    ok "$1: the old packages and the old desktop's files"
}

case $step in
bridge)
    id tester >/dev/null 2>&1 || useradd -u 1000 tester
    mkdir -p $H/.config/forge $H/.local/share/forge-notes $H/.local/share/applications $H/.local/bin
    for a in forge-browser:browser stockpile:stockpile forge-files:files; do
        n=${a%:*} id=${a#*:}
        mkdir -p $H/.local/lib/$n
        echo "dev $n" >$H/.local/lib/$n/$n
        ln -s $H/.local/lib/$n/$n $H/.local/bin/$n
        printf '[Desktop Entry]\nType=Application\nName=%s\nExec="%s/.local/lib/%s/%s"\n' $n $H $n $n \
            >$H/.local/share/applications/org.forgeos.$id.desktop
    done
    printf '[dock]\npinned = ["org.forgeos.browser", "org.forgeos.files", "org.forgeos.stockpile"]\n' >$H/.config/forge/forge.toml
    echo "my note" >$H/.local/share/forge-notes/note
    # The old game daemon as on the laptop: a developer build in a project
    # folder, linked into ~/.local/bin, with the user's own unit and data.
    b=$H/Projects/forge/apps/forge-gamed/build
    mkdir -p $b $H/.local/share/forge-gaming $H/.config/systemd/user/graphical-session.target.wants
    printf '#!/bin/sh\nwhile :; do sleep 5; done\n' >$b/forge-gamed
    chmod +x $b/forge-gamed
    ln -s $b/forge-gamed $H/.local/bin/forge-gamed
    echo "a game" >$H/.local/share/forge-gaming/library-marker
    printf '[Unit]\nPartOf=graphical-session.target\n[Service]\nExecStart=%s/.local/bin/forge-gamed\n[Install]\nWantedBy=graphical-session.target\n' $H \
        >$H/.config/systemd/user/forge-gamed.service
    ln -s $H/.config/systemd/user/forge-gamed.service $H/.config/systemd/user/graphical-session.target.wants/
    chown -R tester:tester $H
    cp -a $H $D/home.was
    loginctl enable-linger tester
    for i in $(seq 30); do systemctl --user -M tester@ daemon-reload 2>/dev/null && break; sleep 1; done
    daemons forgede-session.target
    [ $old = yes ] && [ $new = no ] || fail "the old game daemon does not run before the update"
    systemctl --user -M tester@ stop forgede-session.target forge-gamed.service
    pacman -Q >$D/packages.first
    say "$(wc -l <$D/packages.first) packages recorded"
    as_tester $F/utils/bridge/install-bridge.sh --dry-run >$D/cmd.log 2>&1 || fail "dry run"
    ! pacman -Q forgede >/dev/null 2>&1 || fail "the dry run installed"
    ok "dry run changes nothing"
    B=$F/de/target/bridge/pkgs
    cp $B/forgede-*.pkg.tar.zst $B/extra-1-1-any.pkg.tar.zst
    ! echo y | as_tester $F/utils/bridge/install-bridge.sh >$D/cmd.log 2>&1 || fail "installed with a stray package beside"
    ! pacman -Q forgede >/dev/null 2>&1 || fail "the refused install installed"
    rm $B/extra-1-1-any.pkg.tar.zst
    ok "a package that is not listed: refused"
    echo y | as_tester $F/utils/bridge/install-bridge.sh >$D/cmd.log 2>&1 || fail "install-bridge"
    sums >$D/sums.old
    ! grep -q "No such file" $D/sums.old || fail "files are missing"
    [ "$(pacman -Qqo /usr/bin/forge-comp)" = forgede ] || fail "forge-comp is not forgede's"
    grep -q '"installed": "1.9"' /var/lib/rekindle/state.json || fail "not marked as bridged"
    ok "bridge installed with one sudo pacman -U"
    echo y | as_tester $F/utils/bridge/install-bridge.sh --undo >$D/cmd.log 2>&1 || fail "undo"
    pacman -Q | diff $D/packages.first - >$D/cmd.log || fail "undo: packages differ"
    sums | diff $D/sums.old - >$D/cmd.log || fail "undo: desktop files differ"
    [ ! -e /usr/bin/forge-updates ] && [ ! -e /usr/bin/rekindle ] || fail "undo left the updater"
    ok "undo takes the bridge out and keeps the desktop"
    echo y | as_tester $F/utils/bridge/install-bridge.sh >$D/cmd.log 2>&1 || fail "install for a half undo"
    pacman -Rdd --dbonly --noconfirm forgede >$D/cmd.log 2>&1 || fail "half undo"
    echo y | as_tester $F/utils/bridge/install-bridge.sh --undo >$D/cmd.log 2>&1 || fail "the rest of the undo"
    pacman -Q | diff $D/packages.first - >$D/cmd.log || fail "rerun undo: packages differ"
    sums | diff $D/sums.old - >$D/cmd.log || fail "rerun undo: desktop files differ"
    ok "an undo that stopped half way finishes on the next run"
    echo y | as_tester $F/utils/bridge/install-bridge.sh >$D/cmd.log 2>&1 || fail "install again"
    sums | diff $D/sums.old - >$D/cmd.log || fail "the desktop's files changed"
    pacman -Q >$D/packages.old
    ok "the desktop's files are byte for byte as before"
    update --no-restart
    next after-cut
    # The harness pulls the plug while pacman writes.
    say "installing, and the power will go"
    systemctl reboot
    ;;
after-cut)
    grep -q . /var/log/pacman.log || fail "no pacman log"
    old_system "power cut while installing"
    json status | grep -q '"state":"went-back"' || fail "state: $(json status)"
    update --no-restart
    next fail1
    say "installing the update again"
    systemctl reboot
    ;;
fail1)
    # Nobody ever gets to the desktop: the first two starts of 2.0, the home
    # folder moved over in the first.
    pacman -Qq hearth >/dev/null 2>&1 || fail "not on 2.0"
    as_tester /usr/lib/hearth/forge-home-2 login >$D/cmd.log 2>&1 || fail "home step"
    ls $H/forge-2-backups/ota-*/applied >$D/cmd.log 2>&1 || fail "the home step did not finish"
    [ ! -e $H/.local/lib/forge-browser ] || fail "developer installs are still there"
    ok "first start of 2.0: home moved over, nobody logs in"
    next fail2
    systemctl reboot
    ;;
fail2)
    pacman -Qq hearth >/dev/null 2>&1 || fail "went back already after one start"
    say "second start of 2.0"
    next auto-back
    systemctl reboot
    ;;
auto-back)
    # The third start: Rekindle takes the old system back and restarts.
    if pacman -Qq hearth >/dev/null 2>&1; then
        for i in $(seq 60); do
            say "waiting for Rekindle to go back"
            sleep 3
        done
        fail "did not go back by itself"
    fi
    old_system "after three failed starts"
    json status | grep -q '"state":"went-back"' || fail "state: $(json status)"
    home_back "after three failed starts"
    update --no-restart
    next after-good
    say "installing the update once more"
    systemctl reboot
    ;;
after-good)
    missing=
    for n in $(cat $F/names); do pacman -Qq $n >/dev/null 2>&1 || missing="$missing $n"; done
    [ -z "$missing" ] || fail "not installed:$missing"
    for n in forgede forge-bridge forge-arcade forge-browser; do
        ! pacman -Qq $n 2>/dev/null | grep -qx $n || fail "$n is still there"
    done
    [ "$(cat /usr/share/rekindle/version)" = 2.0 ] || fail "rekindle was not replaced"
    ok "2.0 installed: Hearth and all $(wc -l <$F/names) packages, the old ones gone"
    as_tester /usr/lib/hearth/forge-home-2 login >$D/cmd.log 2>&1 || fail "home step"
    [ ! -e $H/.local/lib/forge-browser ] && [ ! -e $H/.local/lib/stockpile ] && [ ! -L $H/.local/bin/stockpile ] ||
        fail "developer installs are still there"
    grep -q '"org.forgeos.prospector", "org.forgeos.ingot", "org.forgeos.stockpile"' $H/.config/forge/forge.toml ||
        fail "pins: $(cat $H/.config/forge/forge.toml)"
    [ -f $H/.local/share/forge-notes/note ] || fail "the user's data is gone"
    ok "home step: developer installs gone, pins renamed, data kept"
    systemctl --user -M tester@ daemon-reload
    daemons hearth-session.target
    [ $old = no ] && [ $new = yes ] || fail "game daemons on 2.0: $(systemctl --user -M tester@ status firebrand-daemon 2>&1)"
    [ "$(pgrep -u tester -fc '^/usr/bin/(firebrand-daemon|forge-gamed)')" = 1 ] || fail "two game daemons"
    [ -f $H/.local/share/forge-gaming/library-marker ] && [ ! -e $H/.local/share/firebrand ] || fail "the game library moved"
    ok "firebrand-daemon took over, alone, on the same library"
    systemctl --user -M tester@ stop hearth-session.target
    # Somebody logs in on the screen. No getty may take that screen: it would
    # hang up the terminal under the login.
    systemctl mask --runtime autovt@tty2.service getty@tty2.service
    systemd-run --unit=someone -p PAMName=login -p User=root -p TTYPath=/dev/tty2 -p StandardInput=tty \
        -E XDG_SESSION_TYPE=wayland -E XDG_SESSION_CLASS=user -E XDG_SEAT=seat0 -E XDG_VTNR=2 sleep 900 >$D/cmd.log 2>&1
    timeout 20 chvt 2 || say "chvt did not return"
    # (Something on the console, or the harness thinks the machine hangs.)
    for i in $(seq 60); do
        grep -q '"phase": *"good"' /var/lib/rekindle/state.json && break
        say "waiting to be marked good"
        sleep 3
    done
    grep -q '"phase": *"good"' /var/lib/rekindle/state.json ||
        fail "not marked good: $(for s in $(loginctl list-sessions --no-legend | awk '{print $1}'); do loginctl show-session "$s" -pClass -pType -pState | tr '\n' ' '; done; systemctl is-active someone rekindle-watch | tr '\n' ' ')"
    ok "marked good"
    # An app built again after the update: going back must not lose it.
    mkdir -p $H/.local/lib/forge-files
    echo "built after the update" >$H/.local/lib/forge-files/forge-files
    chown -R tester:tester $H/.local/lib
    run json back || fail "back"
    next after-back
    say "going back by choice"
    sleep 5
    systemctl reboot
    ;;
after-back)
    old_system "go back"
    home_back "go back by choice"
    grep -rqs "built after the update" $H/forge-2-backups/ota-*/replaced-* || fail "the app built since was not kept"
    ok "go back: what was built since is in the backup"
    run json check
    run json download || true
    offered=$(json status | grep -o '"forge_packages":\[[^]]*\]')
    case $offered in
    *stockpile*) ok "2.0 is offered again, apps and all" ;;
    *) say "NOTE offered again after going back: ${offered:-nothing}" ;;
    esac
    say "done"
    systemctl poweroff
    ;;
esac
