#!/bin/bash
# Runs in the test machine at every start (vm/run.sh). The step it is on is kept
# in /var/log/vmtest, which going back does not turn back.
exec >/dev/ttyS0 2>&1
export HOME=/root
D=/var/log/vmtest
say() { echo "VMTEST $*"; }
fail() {
    say "FAIL $*"
    say "state: $(cat /var/lib/rekindle/state.json 2>/dev/null)"
    cat $D/apply.log $D/back.log 2>/dev/null
    tail -30 /var/log/rekindle.log 2>/dev/null
    journalctl -b -n 40 --no-pager -u rekindle-watch -u rekindle-update -u polkit
    sync
    systemctl poweroff
    exit 0
}
sub=$(findmnt -nvo FSROOT /)
kernel=$(uname -r)
say "up: root $sub kernel $kernel step $(cat $D/step 2>/dev/null)"
modprobe dummy && [ -d /usr/lib/modules/"$kernel" ] || fail "the running kernel has no modules"
# "early" runs before the watch service, which restarts the old system at once.
if [ "$sub" = /@rekindle-before ]; then
    if [ "${1:-}" = early ]; then
        say "OK started from the old entry: kernel $kernel, modules loaded, $(tr ' ' '\n' </proc/cmdline | grep BOOT_IMAGE)"
        echo "$kernel" >>$D/old-entry
        sync
    fi
    exit 0
fi
[ "${1:-}" != early ] || exit 0
sleep 8
step=$(cat $D/step 2>/dev/null || echo broken)
next() { echo "$1" >$D/step; sync; }
arch() { rm -rf /var/log/vmtest/arch; cp -a $D/arch-"$1" $D/arch; }
json() { rekindle --json "$@"; }
want_state() { json status | grep -q "\"state\":\"$1\"" || fail "state is not $1: $(json status)"; }
update() { # apply arguments
    json check >/dev/null || fail "check: $(json status)"
    json download >/dev/null || fail "download: $(json status)"
    json apply "$@" >$D/apply.log || fail "apply: $(cat $D/apply.log)"
}
old_system() {
    case $kernel in 6.18*) ;; *) fail "not the old kernel: $kernel" ;; esac
    pacman -Q hearth | grep -q "1.0-1" || fail "not the old packages: $(pacman -Q hearth linux)"
    cmp -s /boot/vmlinuz-linux /usr/lib/modules/"$kernel"/vmlinuz || fail "/boot holds another kernel"
}
new_system() {
    case $kernel in 7.*) ;; *) fail "not the new kernel: $kernel" ;; esac
    pacman -Q hearth | grep -q "1.0-2" || fail "not the new packages: $(pacman -Q hearth linux)"
}
fill_boot() { # room for the update, none for a second copy of the old kernel
    free=$(df --output=avail -B1M /boot | tail -1)
    dd if=/dev/zero of=/boot/filler bs=1M count=$((free - 100)) status=none
}

# SCENARIO=real (vm/build.sh): a computer as 2.0.2 left it takes Rekindle and
# forge-start from the feed. The power is cut twice in forge-start's own hook.
if [ "$(cat $D/scenario)" = real ]; then
    server() { echo "Server = http://10.0.2.2:$(cat $D/port)/releases/download/latest-2.1" >/etc/pacman.d/forge-mirrorlist; }
    db=/var/lib/pacman/sync/forge-os.db
    sums() {
        sha256sum /boot/grub/grub.cfg /etc/plymouth/plymouthd.conf /etc/default/grub /boot/vmlinuz-* /boot/initramfs-*
        stat -c '%a %n' /etc/grub.d/10_linux
        ls -A /boot /boot/grub /etc/grub.d | grep -vx themes
    }
    keys() { echo "VMKEY $*"; sleep $((2 + $# / 8)); }
    shot() { sleep 2; echo "VMSHOT $1"; sleep 2; }
    sddm_is_it() { # when
        [ "$(readlink -f /etc/systemd/system/display-manager.service)" = /usr/lib/systemd/system/sddm.service ] ||
            fail "$1: display-manager.service is $(readlink /etc/systemd/system/display-manager.service)"
        systemctl is-active -q sddm || fail "$1: SDDM is not running: $(journalctl -b -u sddm --no-pager | tail -20)"
    }
    in_session() { journalctl -b -t vmsession -o cat | grep -q "SESSION user=asha "; }
    sddm_login() { # a password typed into SDDM; the session stays a while
        mkdir -p /var/lib/vmtest && touch /var/lib/vmtest/long
        sleep 10
        keys s u n s h i n e
        keys ret
        for _ in $(seq 60); do in_session && break; sleep 1; done
        in_session || { shot no-session; fail "$1: SDDM did not log in: $(journalctl -b -u sddm --no-pager | tail -20)"; }
        rm /var/lib/vmtest/long
    }
    switched() { grep -q '"done": *true' /var/lib/rekindle/login.json 2>/dev/null; }
    # The next rename of the display-manager link ($1: link, before it;
    # renamed, after it) waits for the plug to be pulled.
    cut_switch() {
        [ -e /usr/bin/mv.real ] || cp -a /usr/bin/mv /usr/bin/mv.real
        printf '%s\n' '#!/bin/sh' 'case "$*" in *display-manager.service*)' \
            '  p=$(cat /var/log/vmtest/cut-switch 2>/dev/null)' \
            '  [ "$p" != renamed ] || /usr/bin/mv.real "$@"' \
            '  if [ -n "$p" ]; then' \
            '    /usr/bin/mv.real /var/log/vmtest/cut-switch /var/log/vmtest/cut-switch-seen; sync -f /var/log/vmtest' \
            '    echo "VMCUT switching the login screen ($p)" >/dev/ttyS0; sleep 600' \
            '  fi ;;' 'esac' 'exec /usr/bin/mv.real "$@"' >$D/mv
        install -m755 $D/mv /usr/bin/mv
        echo "$1" >$D/cut-switch
        sync
    }
    mv_back() { [ ! -e /usr/bin/mv.real ] || /usr/bin/mv.real -f /usr/bin/mv.real /usr/bin/mv; sync; }
    lts() { case $kernel in *lts*) ;; *) return 1 ;; esac; }
    good() { grep -q '"phase": *"good"' /var/lib/rekindle/state.json; }
    look_old() {
        grep -qx Theme=forge-os /etc/plymouth/plymouthd.conf || fail "splash: $(cat /etc/plymouth/plymouthd.conf)"
        [ ! -e /boot/grub/themes/forge ] || fail "the new theme is on /boot"
        [ ! -e /etc/grub.d/10_forge ] && ! pacman -Q forge-start >/dev/null 2>&1 || fail "forge-start is there"
        for k in linux linux-lts; do
            lsinitcpio /boot/initramfs-$k.img | grep -q themes/forge-os/ || fail "no old splash in the $k image"
        done
    }
    old_packages() {
        [ "$(pacman -Q hearth rekindle linux | tr '\n' ' ')" = "hearth 1.0-1 rekindle 2.0.2-1 linux 7.0-1 " ] ||
            fail "not as before: $(pacman -Q hearth rekindle linux)"
    }
    went_back() { # which
        grep -qx "$1" $D/cut-seen || fail "the power was not cut while the $1 were made: $(tail -40 /var/log/rekindle.log)"
        for _ in $(seq 60); do
            json status | grep -q '"state":"went-back"' && break
            sleep 5
        done
        want_state went-back
        lts && fail "started the spare: $kernel"
        old_packages
        # The Rekindle that goes back here is 2.0.2's, which does not know the new
        # theme: its files stay on /boot, named by nothing. Noted and cleared.
        if [ -e /boot/grub/themes/forge ]; then
            grep -q themes/forge /boot/grub/grub.cfg && fail "the old menu names the new theme"
            say "NOTE unused theme files left on /boot: $(du -sh /boot/grub/themes/forge | cut -f1)"
            rm -rf /boot/grub/themes
        fi
        # grub-mkconfig's own half-written file, where it was cut; unread, and
        # written over by the next run.
        if [ -e /boot/grub/grub.cfg.forge.new ]; then
            say "NOTE a half-written menu left beside the old one: grub.cfg.forge.new"
            rm /boot/grub/grub.cfg.forge.new
        fi
        look_old
        sums | diff $D/sums - >$D/diff.log || fail "not as before: $(cat $D/diff.log)"
        say "OK a power cut while forge-start made the $1: started, went back, everything as before"
    }
    cut_update() { # which next-step
        arch good
        update --no-restart
        want_state needs-restart
        echo "$1" >$D/cut
        next "$2"
        say "installing with the screen, to be cut at the $1"
        sync
        systemctl reboot
    }
    someone() {
        systemctl mask --runtime autovt@tty2.service getty@tty2.service
        systemd-run --unit=someone -p PAMName=login -p User=root -p TTYPath=/dev/tty2 -p StandardInput=tty \
            -E XDG_SESSION_TYPE=wayland -E XDG_SESSION_CLASS=user -E XDG_SEAT=seat0 -E XDG_VTNR=2 sleep 900
        timeout 20 chvt 2 || say "chvt did not return"
    }
    watch_again() {
        systemctl restart rekindle-watch
        sleep 3
        for _ in $(seq 60); do
            [ "$(systemctl is-active rekindle-watch)" = active ] || break
            sleep 2
        done
    }
    case $step in
    broken)
        pacman-key --init >/dev/null 2>&1 || fail "no keyring"
        server
        pacman -U --noconfirm $D/forge-keyring.pkg.tar.zst >$D/keyring.log 2>&1 || fail "$(cat $D/keyring.log)"
        useradd -m -c Asha asha && echo asha:sunshine | chpasswd || fail "no user"
        systemctl reset-failed sddm 2>/dev/null
        cp /var/vm/default-grub /etc/default/grub
        grub-install --target=x86_64-efi --efi-directory=/boot --removable --no-nvram --force >$D/grub.log 2>&1 || fail "$(cat $D/grub.log)"
        grub-mkconfig -o /boot/grub/grub.cfg >$D/grub.log 2>&1 || fail "$(cat $D/grub.log)"
        next as-202
        systemctl reboot
        ;;
    as-202)
        lts && fail "started the spare: $kernel"
        old_packages
        look_old
        sddm_is_it "2.0.2"
        shot sddm-before
        sums >$D/sums
        say "OK a 2.0.2 computer: $(pacman -Q rekindle linux linux-lts | tr '\n' ' ')"
        cut_update images cut-images
        ;;
    cut-images)
        went_back images
        cut_update menu cut-menu
        ;;
    cut-menu)
        went_back menu
        arch good
        update --no-restart
        want_state needs-restart
        next updated
        say "installing with the screen"
        sync
        systemctl reboot
        ;;
    updated)
        lts && fail "started the spare: $kernel"
        [ "$(pacman -Q hearth rekindle linux forge-start | tr '\n' ' ')" = "hearth 1.0-2 rekindle 2.1-1 linux 7.0-2 forge-start 2.1.0-1 " ] ||
            fail "not updated: $(pacman -Q hearth rekindle linux forge-start) $(tail -30 /var/log/rekindle.log)"
        grep -qx Theme=forge /etc/plymouth/plymouthd.conf || fail "splash: $(forge-start status) $(tail -30 /var/log/rekindle.log)"
        for k in linux linux-lts; do
            lsinitcpio /boot/initramfs-$k.img | grep -q themes/forge/forge.script || fail "no new splash in the $k image"
        done
        grep -q '^menuentry .Forge OS (Linux ' /boot/grub/grub.cfg && grep -q '^menuentry .Forge OS, spare kernel (' /boot/grub/grub.cfg ||
            fail "menu: $(grep menuentry /boot/grub/grub.cfg)"
        grep -q 'set theme=.*themes/forge/theme.txt' /boot/grub/grub.cfg || fail "no theme in the menu"
        pacman -Q forge-login greetd >/dev/null || fail "no forge-login or greetd: $(tail -30 /var/log/rekindle.log)"
        sddm_is_it "first start after the update"
        [ "$(forge-login status)" = sddm ] || fail "status $(forge-login status) before the update is good"
        systemctl is-active -q forge-greetd && fail "Forge's login screen already runs"
        say "OK the first start after the update is still SDDM"
        # Asked to keep SDDM: held to, until the choice is taken away.
        mkdir -p /var/lib/rekindle && echo '{"keep_sddm": true}' >/var/lib/rekindle/choices.json
        say "OK updated by the 2.0.2 Rekindle: new splash in both images, plain names, theme: $(grep -o "^menuentry '[^']*'" /boot/grub/grub.cfg | cut -d\' -f2 | tr '\n' ';')"
        sddm_login "after the update"
        for _ in $(seq 60); do good && break; sleep 5; done
        good || fail "not marked good: $(loginctl list-sessions) $(grep phase /var/lib/rekindle/state.json)"
        say "OK the password logs in at SDDM, and the update is marked good"
        for _ in $(seq 40); do [ -e $db ] && break; sleep 3; done
        [ -s $db ] && [ -s $db.sig ] || fail "no signed database: $(ls /var/lib/pacman/sync) $(journalctl -b -u rekindle-watch --no-pager | tail -20)"
        pacman -Qu >$D/qu.log 2>&1
        grep -qi 'does not exist\|warning.*forge-os' $D/qu.log && fail "pacman still warns: $(cat $D/qu.log)"
        say "OK the signed [forge-os] database came, pacman says nothing about it"
        sleep 5
        sddm_is_it "keep_sddm"
        [ "$(forge-login status)" = sddm ] && ! switched || fail "keep_sddm not held to: $(forge-login status)"
        say "OK keep_sddm: marked good, the login screen is left as it is"
        rm -f $db $db.sig
        nic=$(ls /sys/class/net | grep -m1 '^en')
        ip link set "$nic" down
        watch_again
        [ ! -e $db ] || fail "a database without a network"
        journalctl -b -u rekindle-watch --no-pager | grep -q "could not be fetched yet" || fail "not said: $(journalctl -b -u rekindle-watch --no-pager | tail -15)"
        systemctl is-failed rekindle-watch >/dev/null && fail "the watch service failed"
        good || fail "no longer good"
        say "OK no network: said once it could not be fetched, the service did not fail"
        ip link set "$nic" up
        for _ in $(seq 20); do ip route | grep -q default && break; sleep 1; done
        watch_again
        [ -s $db ] && [ -s $db.sig ] || fail "not fetched with the network back"
        say "OK fetched when the network was back"
        rm /var/lib/rekindle/choices.json
        cut_switch link
        next cut-link
        say "installing with the screen, the choice taken back: cut before the link is renamed"
        systemctl restart --no-block rekindle-watch
        sleep 120
        fail "no switch: $(journalctl -b -u rekindle-watch --no-pager | tail -20)"
        ;;
    cut-link)
        mv_back
        grep -qx link $D/cut-switch-seen || fail "the power was not cut before the rename"
        sddm_is_it "power cut before the rename"
        say "OK a power cut before the rename: SDDM, as before; login.json $(cat /var/lib/rekindle/login.json)"
        # Rekindle does not try twice after a cut (it noted it first): asked again here.
        rm /var/lib/rekindle/login.json
        # (The switch waits for somebody to be in.)
        sddm_login "after the first cut"
        cut_switch renamed
        next cut-renamed
        say "installing with the screen: cut after the link is renamed"
        systemctl restart --no-block rekindle-watch
        sleep 120
        fail "no switch: $(journalctl -b -u rekindle-watch --no-pager | tail -20)"
        ;;
    cut-renamed)
        mv_back
        grep -qx renamed $D/cut-switch-seen || fail "the power was not cut after the rename"
        now=$(forge-login status)
        say "after the second cut the login screen is: $now"
        case $now in
        sddm)
            sddm_is_it "rename not on the disk"
            rm /var/lib/rekindle/login.json
            sddm_login "after the second cut"
            systemctl restart rekindle-watch
            for _ in $(seq 30); do [ "$(forge-login status)" = forge ] && break; sleep 2; done
            [ "$(forge-login status)" = forge ] || fail "not switched: $(journalctl -b -u rekindle-watch --no-pager | tail -20)"
            next greeter
            sync
            systemctl reboot
            exit 0
            ;;
        forge) ;;
        *) fail "login screen: $now" ;;
        esac
        next greeter
        say "OK a power cut just after the rename: a login screen starts"
        sync
        systemctl reboot
        ;;
    greeter)
        for _ in $(seq 90); do [ -e /var/lib/forge-login/greeter/up ] && break; sleep 1; done
        [ "$(forge-login status)" = forge ] && systemctl is-active -q forge-greetd && [ -e /var/lib/forge-login/greeter/up ] ||
            fail "no login screen: $(forge-login status) $(journalctl -b -u forge-greetd -t forge-greeter --no-pager | tail -20)"
        systemctl is-active -q sddm && fail "SDDM runs as well"
        sleep 10
        shot greeter
        keys s u n s h i n e
        keys ret
        for _ in $(seq 45); do journalctl -b -t vmsession -o cat | grep -q "SESSION user=asha " && break; sleep 1; done
        journalctl -b -t vmsession -o cat | grep -q "SESSION user=asha " || { shot no-session; fail "no session: $(journalctl -b -u forge-greetd -t forge-greeter --no-pager | tail -20)"; }
        say "OK Forge's login screen: the password logs in"
        for _ in $(seq 40); do journalctl -b -t vmsession -o cat | grep -q "SESSION hearth ended" && break; sleep 1; done
        [ "$(cat /var/lib/forge-login/failures 2>/dev/null || echo 0)" = 0 ] || fail "failures counted: $(cat /var/lib/forge-login/failures)"
        id=$(sed -n "s/.*spare kernel.*menuentry_id_option '\([^']*\)'.*/\1/p" /boot/grub/grub.cfg | head -1)
        [ -n "$id" ] || fail "no id for the spare"
        grub-reboot "$id" || fail "grub-reboot"
        next spare
        systemctl reboot
        ;;
    spare)
        lts || fail "the spare did not start: $kernel"
        say "OK the spare kernel starts: $kernel"
        [ "$(forge-login status)" = forge ] || fail "login screen on the spare: $(forge-login status)"
        next default-again
        systemctl reboot
        ;;
    default-again)
        lts && fail "still the spare: $kernel"
        say "OK the next start is the newest kernel again: $kernel"
        # Written first: going back restarts the computer by itself, sometimes
        # before this script gets further.
        next after-back
        say "going back"
        json back >$D/back.log || fail "back: $(cat $D/back.log)"
        sleep 5
        systemctl reboot
        ;;
    after-back)
        lts && fail "started the spare: $kernel"
        old_packages
        look_old
        sums | diff $D/sums - >$D/diff.log || fail "not as before: $(cat $D/diff.log)"
        pacman -Q forge-login >/dev/null 2>&1 && fail "forge-login is still installed"
        for _ in $(seq 30); do systemctl is-active -q sddm && break; sleep 1; done
        sleep 5
        sddm_is_it "after going back"
        shot sddm-after
        sddm_login "after going back"
        say "OK rekindle back: old menu (byte for byte), old splash and images, no theme on /boot, SDDM running"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=soname (vm/build.sh): Arch renames a library that Etch loads.
if [ "$(cat $D/scenario)" = soname ]; then
    why="Etch still needs libforgetest.so.0; the system part waits for a new Etch."
    case $step in
    broken)
        pacman -Q etch libforgetest | tr '\n' ' ' | grep -q "etch 1.0-1 libforgetest 1-1" || fail "not as built"
        arch good
        update --no-restart
        want_state needs-restart
        next after-soname
        say "installing while Arch would take a library away"
        systemctl reboot
        ;;
    after-soname)
        case $kernel in 6.18*) ;; *) fail "the system part was installed: $kernel" ;; esac
        pacman -Q etch hearth libforgetest | tr '\n' ' ' | grep -q "etch 1.0-1 hearth 1.0-2 libforgetest 1-1" ||
            fail "wrong packages: $(pacman -Q etch hearth libforgetest)"
        [ -e /usr/lib/libforgetest.so.0 ] || fail "the library is gone"
        say "OK Forge's part was installed alone, the system part waits"
        json check >/dev/null || fail "check: $(json status)"
        want_state waiting
        json status | grep -qF "$why" || fail "not said why: $(json status)"
        say "OK said why: $why"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=screen (vm/build.sh): the restart screen while a driver is built.
if [ "$(cat $D/scenario)" = screen ]; then
    built() { cat /var/lib/rekindle/builds.json 2>/dev/null; }
    case $step in
    broken)
        /usr/lib/rekindle/rekindle-root screen >$D/screen.log || fail "$(cat $D/screen.log)"
        grep -q SetSystemUpdateFunction /usr/share/plymouth/themes/forge-os/forge-os.script || fail "the theme is the old one: $(cat $D/screen.log)"
        mkinitcpio -P >$D/images.log 2>&1 || fail "$(cat $D/images.log)"
        say "OK the theme was replaced and the start-up images made again"
        mkdir -p /var/lib/rekindle
        echo '{"standin":300}' >/var/lib/rekindle/builds.json
        # So that the trial is seen to write it.
        rm /var/lib/rekindle/builds.json
        arch good
        update --no-restart
        want_state needs-restart
        built | grep -q '"standin":300' || fail "the trial build was not followed: $(built)"
        say "OK the trial build was counted from its make.log: $(built)"
        next after-screen
        say "installing with the screen"
        sync
        systemctl reboot
        ;;
    after-screen)
        new_system
        built | grep -q '"standin":300' || fail "$(built)"
        dkms status | grep -q "^standin/1.0, $kernel, .*: installed" || fail "drivers: $(dkms status)"
        say "OK updated, the driver built at the restart"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=cleanup (vm/build.sh): the chosen clean-up, done as an older Rekindle
# would leave it to: real pacman, its hooks, mkinitcpio, grub-mkconfig and GRUB.
# No NVIDIA card here.
if [ "$(cat $D/scenario)" = cleanup ]; then
    first() { grep -m1 -oE '/vmlinuz-[^ 	]+' /boot/grub/grub.cfg; }
    base() { cat /usr/lib/modules/"$kernel"/pkgbase; }
    have() { pacman -Qq "$1" >/dev/null 2>&1; }
    case $step in
    broken)
        sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=1/' /etc/default/grub
        printf '%s\n' 'GRUB_CMDLINE_LINUX="console=ttyS0 systemd.mask=serial-getty@ttyS0.service"' \
            'GRUB_TERMINAL=serial' 'GRUB_SERIAL_COMMAND="serial --unit=0 --speed=115200"' \
            'GRUB_TOP_LEVEL="/boot/vmlinuz-linux-lts"' >>/etc/default/grub
        grub-mkconfig -o /boot/grub/grub.cfg >$D/mkconfig.log 2>&1 || fail "$(cat $D/mkconfig.log)"
        next on-lts
        say "as the laptop is: LTS is the default"
        systemctl reboot
        ;;
    on-lts)
        [ "$(base)" = linux-lts ] || fail "not on LTS: $kernel"
        useradd -m -G wheel me || fail "no user"
        install -d -o me -g me /home/me/.config /home/me/.config/rekindle
        echo '{"newest_kernel": true, "remove": ["linux-zen","linux-zen-headers","ollama-cuda","cuda","cccl"]}' >/home/me/.config/rekindle/choices.json
        chown me:me /home/me/.config/rekindle/choices.json
        chmod 644 /home/me/.config/rekindle/choices.json
        pacman -D --asdeps ollama opencl-nvidia cccl cuda >/dev/null || fail "install reasons"
        mkdir -p /var/lib/rekindle
        echo '{"phase":"installed","version":"2.0.2","undo":false}' >/var/lib/rekindle/state.json
        arch good
        pacman -Sy >$D/sync.log 2>&1 || fail "$(cat $D/sync.log)"
        pacman -S --noconfirm linux >$D/linux.log 2>&1 || fail "$(cat $D/linux.log)"
        grep -q "Choosing the kernel that starts" $D/linux.log || fail "the hook did not run: $(cat $D/linux.log)"
        [ "$(first)" = /vmlinuz-linux ] || fail "first is $(first): $(cat $D/linux.log)"
        grep -q vmlinuz-linux-lts /boot/grub/grub.cfg || fail "the spare is gone"
        grep -q custom.cfg /boot/grub/grub.cfg || fail "custom.cfg is not read"
        grep -qx 'GRUB_TOP_LEVEL="/boot/vmlinuz-linux"' /etc/default/grub || fail "$(cat /etc/default/grub)"
        have cuda && have linux-zen || fail "removed before the new system was seen to work"
        say "OK the real hook made the newest kernel the default: $(tr '\n' ' ' <$D/linux.log | grep -o 'The newest kernel[^.]*')"
        next on-new
        systemctl reboot
        ;;
    on-new)
        [ "$(base)" = linux ] || fail "GRUB did not start the newest: $kernel"
        say "OK GRUB started the newest kernel by itself: $kernel"
        systemctl mask --runtime autovt@tty2.service getty@tty2.service
        systemd-run --unit=someone -p PAMName=login -p User=root -p TTYPath=/dev/tty2 -p StandardInput=tty \
            -E XDG_SESSION_TYPE=wayland -E XDG_SESSION_CLASS=user -E XDG_SEAT=seat0 -E XDG_VTNR=2 sleep 600
        timeout 20 chvt 2 || say "chvt did not return"
        for _ in $(seq 50); do
            have cuda || have linux-zen || break
            say "waiting for the clean-up: $(cat /var/lib/rekindle/cleanup.json)"
            sleep 5
        done
        sleep 10
        for p in cuda cccl ollama-cuda linux-zen linux-zen-headers; do have $p && fail "$p is still there: $(cat /var/lib/rekindle/cleanup.json) $(journalctl -b -u rekindle-watch --no-pager | tail -20)"; done
        for p in ollama ollama-vulkan opencl-nvidia linux linux-lts; do have $p || fail "$p is gone"; done
        grep -q '"phase": *"good"' /var/lib/rekindle/state.json || fail "not good: $(cat /var/lib/rekindle/state.json)"
        [ "$(first)" = /vmlinuz-linux ] || fail "first is $(first)"
        grep -q vmlinuz-linux-zen /boot/grub/grub.cfg && fail "Zen is still in the start menu"
        grep -q vmlinuz-linux-lts /boot/grub/grub.cfg || fail "the spare is gone"
        [ -e /boot/vmlinuz-linux-zen ] && fail "Zen's image is still on /boot"
        json status | grep -q '"waiting":""' || fail "$(json status)"
        say "OK the next start cleaned up: $(cat /var/lib/rekindle/cleanup.json)"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=click (vm/build.sh): "Update" as the page runs it, and nothing else.
if [ "$(cat $D/scenario)" = click ]; then
    case $step in
    broken)
        arch good
        next after-click
        say "one click"
        json update >$D/click.log || fail "update: $(cat $D/click.log)"
        seen=""
        for _ in $(seq 600); do
            now=$(json status | grep -o '"message":"[^"]*","needs' | cut -d\" -f4)
            [ -z "$now" ] || [ "$now" = "$seen" ] || say "page: $(json status | grep -o '"percent":[^,]*') $now"
            seen=$now
            json status | grep -Eq '"state":"(failed|refused)"|"note":"[^"]' && fail "stopped: $(json status)"
            sleep 1
        done
        fail "no restart: $(json status)"
        ;;
    after-click)
        new_system
        json status | grep -q '"note":""' || fail "something was said: $(json status)"
        say "OK one click led to the new version, restarted by itself"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=repo (vm/build.sh): pacman beside Rekindle, on the signed [forge-os].
if [ "$(cat $D/scenario)" = repo ]; then
    server() { echo "Server = http://10.0.2.2:$(cat $D/port)/releases/download/latest-$1" >/etc/pacman.d/forge-mirrorlist; }
    block() { grep -B1 -A3 '^\[forge-os\]' /etc/pacman.conf | grep -q 'Required DatabaseRequired' || fail "no block: $(cat /etc/pacman.conf)"; }
    synced() { rm -f /var/lib/pacman/sync/forge-os.db*; pacman -Sy >$D/sync.log 2>&1 || fail "pacman -Sy: $(cat $D/sync.log)"; }
    case $step in
    broken)
        arch none
        pacman-key --init >/dev/null 2>&1 || fail "no keyring"
        cp /etc/pacman.conf $D/conf.before
        pacman -U --noconfirm $D/forge-keyring.pkg.tar.zst >$D/keyring.log 2>&1 || fail "$(cat $D/keyring.log)"
        block
        [ "$(grep -n '^\[' /etc/pacman.conf | grep -v options | head -1 | cut -d: -f2)" = "[forge-os]" ] || fail "not first: $(cat /etc/pacman.conf)"
        say "OK the package added its repository"
        server unsigned
        rm -f /var/lib/pacman/sync/forge-os.db*
        pacman -Sy >$D/sync.log 2>&1 && fail "an unsigned database was taken"
        say "OK an unsigned database is refused"
        server 2.1
        synced
        pacman -Su --noconfirm >$D/su.log 2>&1 || fail "pacman -Su: $(cat $D/su.log)"
        pacman -Q hearth | grep -q "1.0-2" || fail "not upgraded: $(cat $D/su.log)"
        grep -q "safer way" $D/su.log || fail "no note: $(cat $D/su.log)"
        say "OK upgraded by pacman, signatures checked, with the note"
        arch good
        update --no-restart
        want_state needs-restart
        next after-pacman
        systemctl reboot
        ;;
    after-pacman)
        case $kernel in 7.*) ;; *) fail "not the new kernel: $kernel" ;; esac
        pacman -Q hearth | grep -q "1.0-3" || fail "not updated: $(pacman -Q hearth)"
        grep -q "safer way" /var/log/rekindle.log && fail "the note was printed inside Rekindle"
        block
        server 2.2
        synced
        [ -z "$(pacman -Qu)" ] || fail "pacman still sees upgrades: $(pacman -Qu)"
        say "OK after Rekindle pacman has nothing to do"
        json back >$D/back.log || fail "back: $(cat $D/back.log)"
        next after-back
        say "going back"
        sleep 5
        systemctl reboot
        ;;
    after-back)
        case $kernel in 6.18*) ;; *) fail "not the old kernel: $kernel" ;; esac
        pacman -Q hearth | grep -q "1.0-2" || fail "not the version from before: $(pacman -Q hearth)"
        block
        server 2.2
        synced
        say "OK went back to what pacman had installed; pacman -Sy still works"
        pacman -R --noconfirm forge-keyring >$D/remove.log 2>&1 || fail "$(cat $D/remove.log)"
        cmp -s /etc/pacman.conf $D/conf.before || fail "pacman.conf not as before: $(diff $D/conf.before /etc/pacman.conf)"
        pacman -Sy >$D/sync.log 2>&1 || fail "pacman -Sy without the package: $(cat $D/sync.log)"
        say "OK removing the package restores pacman.conf"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

# SCENARIO=dkms (vm/build.sh):
 three kernels, and a driver that only ever
# compiled for the running one, as NVIDIA's on a laptop with LTS beside others.
if [ "$(cat $D/scenario)" = dkms ]; then
    has() { dkms status | grep -q "^$1/1.0, $2, .*: installed"; }
    drivers() { # release of the running kernel's line
        has standin "$1" && ! has standin "$1-two" && ! has standin "$1-three" &&
            has pad "$1" && has pad "$1-two" && has pad "$1-three" || fail "drivers: $(dkms status)"
    }
    case $step in
    broken)
        drivers "$kernel"
        arch good
        update --no-restart
        want_state needs-restart
        next after-dkms
        say "updating three kernels, two without the stand-in driver"
        systemctl reboot
        ;;
    after-dkms)
        new_system
        [ "$(pacman -Q linux linux-two linux-three | grep -c ' 7.0-2$')" = 3 ] || fail "not all kernels: $(pacman -Q linux linux-two linux-three)"
        failed=$(grep -c "Bad return status for module build" /var/log/rekindle.log)
        [ "$failed" = 2 ] || fail "$failed builds failed, not 2"
        drivers "$kernel"
        grep -Eq '"phase": *"(installed|good)"' /var/lib/rekindle/state.json || fail "not installed: $(cat /var/lib/rekindle/state.json)"
        say "OK three kernels updated; the driver two of them never had did not stop it"
        say "done"
        systemctl poweroff
        ;;
    esac
    exit 0
fi

case $step in
broken)
 # A kernel update after which the system does not start.
    arch broken
    update --no-restart
    want_state needs-restart
    next after-broken
    say "installing a kernel that will not start"
    systemctl reboot
    ;;
after-broken)
    old_system
    grep -q . $D/old-entry || fail "the old entry was never booted"
    want_state went-back
    say "OK the computer went back by itself: $(json status | grep -o '"message":"[^"]*"')"
    arch good
    update --no-restart
    next after-good
    say "installing a good update"
    systemctl reboot
    ;;
after-good)
    new_system
    # Somebody logs in on the screen. No getty may take that screen: it would
    # hang up the terminal under the login.
    systemctl mask --runtime autovt@tty2.service getty@tty2.service
    systemd-run --unit=someone -p PAMName=login -p User=root -p TTYPath=/dev/tty2 -p StandardInput=tty \
        -E XDG_SESSION_TYPE=wayland -E XDG_SESSION_CLASS=user -E XDG_SEAT=seat0 -E XDG_VTNR=2 sleep 600
    timeout 20 chvt 2 || say "chvt did not return"
    for _ in $(seq 40); do
        say "waiting $(cut -d' ' -f1 /proc/uptime): someone is $(systemctl is-active someone), $(loginctl list-sessions --no-legend | wc -l) sessions"
        grep -q '"phase": *"good"' /var/lib/rekindle/state.json && break
        for s in $(loginctl list-sessions --no-legend | awk '{print $1}'); do
            say "waiting $(cut -d' ' -f1 /proc/uptime) session $s $(loginctl show-session "$s" -pClass -pType -pState -pTimestampMonotonic | tr '\n' ' ')"
        done
        sleep 5
    done
    grep -q '"phase": *"good"' /var/lib/rekindle/state.json || fail "not marked good: $(loginctl list-sessions)"
    grep -q '^rekindle=' /boot/grub/grubenv && fail "GRUB still prefers the old system"
    say "OK the good update is marked good"
    echo "a week of work" >/var/lib/since-update
    next after-back
    json back >$D/back.log || fail "back: $(cat $D/back.log)"
    say "going back by choice"
    sleep 5
    systemctl reboot
    ;;
after-back)
    old_system
    [ -e /var/lib/since-update ] && fail "/var did not go back"
    name=$(json status | grep -o '"name":"[^"]*"' | cut -d\" -f4)
    device=$(json status | grep -o '"device":"[^"]*"' | cut -d\" -f4)
    mount -o subvol="$name" "$device" /mnt || fail "the kept system does not mount: $(json status)"
    grep -q "a week of work" /mnt/var/lib/since-update || fail "what was written since the update is gone"
    umount /mnt
    say "OK went back by choice"
    say "OK what was written since the update is in $name on $device"
    arch good
    update --tonight
    json status | grep -q '"tonight":true' || fail "not waiting for tonight"
    next tonight
    say "shutting down for the night"
    systemctl poweroff
    ;;
tonight)
    new_system
    grep -q '"tonight": *false' /var/lib/rekindle/state.json || fail "still waiting for tonight"
    say "OK installed at shutdown, then powered off"
    json back >$D/back.log || fail "back: $(cat $D/back.log)"
    next cut
    sleep 5
    systemctl reboot
    ;;
cut) # The harness pulls the plug while pacman writes.
    old_system
    arch good
    update --no-restart
    next after-cut
    say "installing, and the power will go"
    systemctl reboot
    ;;
after-cut)
    old_system
    say "OK a power cut while installing left the old system"
    fill_boot
    arch broken
    : >$D/old-entry
    update --no-restart
    next after-full
    say "installing a kernel that will not start, with /boot full"
    systemctl reboot
    ;;
after-full)
    old_system
    grep -q . $D/old-entry || fail "the old entry was never booted"
    rm -f /boot/filler
    want_state went-back
    say "OK went back with no room for the old kernel on /boot"
    # A card on NVIDIA's driver, and a new kernel that would have none.
    mkdir -p /tmp/pci/0000:01:00.0
    echo 0x10de >/tmp/pci/0000:01:00.0/vendor
    echo 0x030000 >/tmp/pci/0000:01:00.0/class
    ln -s ../nvidia /tmp/pci/0000:01:00.0/driver
    mount --bind /tmp/pci /sys/bus/pci/devices || fail "no pretend card"
    arch good
    json check >/dev/null || fail "check: $(json status)"
    json download >/dev/null || fail "download: $(json status)"
    json apply --no-restart >$D/apply.log && fail "accepted a kernel with no NVIDIA module"
    grep -q "NVIDIA driver" $D/apply.log || fail "refused for something else: $(cat $D/apply.log)"
    [ -e /system-update ] && fail "an update is waiting all the same"
    say "OK refused without an NVIDIA module: $(tail -1 $D/apply.log | grep -o '"error":"[^"]*"')"
    say "done"
    systemctl poweroff
    ;;
esac
