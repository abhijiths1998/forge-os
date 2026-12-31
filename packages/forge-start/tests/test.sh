#!/usr/bin/env bash
# The start menu's names and forge-start's apply and undo, in a scratch root
# with stand-ins for GRUB, mkinitcpio and df. Nothing of this computer is read
# or changed. The real programs are tried in a virtual machine (tests/vm.sh).
#   tests/test.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
PKG=$PWD
T=$(mktemp -d); trap 'chmod -R u+w "$T"; rm -rf "$T"' EXIT
# shellcheck disable=SC2016  # stand-in scripts are written literally
passed=0 failed=0
is() { # what, command...
    local what=$1; shift
    if "$@" >/dev/null 2>&1; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL: $what"; fi
}
has() { grep -qF -- "$2" <<<"$1"; }
hasnt() { ! grep -qF -- "$2" <<<"$1"; }

# ----------------------------- A scratch computer -------------------------

machine() { # name kernel...
    R=$T/$1; shift
    export FORGE_START_ROOT=$R
    mkdir -p "$R"/{boot/grub,etc/{default,grub.d,plymouth},var/lib,bin,usr/share/forge-start} \
        "$R"/usr/share/plymouth/themes/{forge,forge-os}
    cp -R grub "$R/usr/share/forge-start/"
    cp plymouth/* "$R/usr/share/plymouth/themes/forge/"
    cp ../../profile/airootfs/usr/share/plymouth/themes/forge-os/* "$R/usr/share/plymouth/themes/forge-os/"
    printf '[Daemon]\nTheme=forge-os\nShowDelay=0\n' >"$R/etc/plymouth/plymouthd.conf"
    echo 'GRUB_DEFAULT=0' >"$R/etc/default/grub"
    for k in "$@"; do kernel "$k"; done
    cp 10_forge "$R/etc/grub.d/"
    fake_10_linux >"$R/etc/grub.d/10_linux"
    chmod +x "$R/etc/grub.d/10_linux"

    cat >"$R/bin/grub-mkconfig" <<'S'
#!/usr/bin/env bash
[[ -e $FORGE_START_ROOT/fail-mkconfig ]] && exit 1
{
    echo 'set default=0'
    for s in "$FORGE_START_ROOT"/etc/grub.d/10_*; do [[ -x $s ]] && { "$s" || exit 1; }; done
    echo 'source $prefix/custom.cfg'
} >"$2"
S
    cat >"$R/bin/mkinitcpio" <<'S'
#!/usr/bin/env bash
theme=$(sed -n 's/^Theme=//p' "$FORGE_START_ROOT/etc/plymouth/plymouthd.conf")
for i in "$FORGE_START_ROOT"/boot/initramfs-*.img; do
    printf 'usr/bin/plymouthd\nusr/share/plymouth/themes/%s/%s.script\n' "$theme" "$theme" >"$i"
    [[ ! -e $FORGE_START_ROOT/fail-mkinitcpio ]] || { : >"$i"; exit 1; }
done
S
    printf '#!/bin/sh\ncat "$1"\n' >"$R/bin/lsinitcpio"
    cat >"$R/bin/df" <<'S'
#!/usr/bin/env bash
full=1000000
case ${!#} in "$FORGE_START_ROOT"/boot*) [[ -e $FORGE_START_ROOT/boot-full ]] && full=100 ;; esac
printf 'x\nfs 1 1 %s 1%% /\n' "$full"
S
    chmod +x "$R"/bin/*
    PATH="$R/bin:/usr/bin" grub-mkconfig -o "$R/boot/grub/grub.cfg"
}
kernel() { # pkgbase
    local v
    case $1 in linux) v=7.3.11-arch1-2 ;; linux-lts) v=6.18.71-1-lts ;; linux-zen) v=7.3.9-zen1-1-zen ;; *) v=1.2.3-1 ;; esac
    mkdir -p "$R/usr/lib/modules/$v"
    echo "$1" >"$R/usr/lib/modules/$v/pkgbase"
    echo kernel >"$R/boot/vmlinuz-$1"
    printf 'usr/bin/plymouthd\nusr/share/plymouth/themes/forge-os/forge-os.script\n' >"$R/boot/initramfs-$1.img"
}
# What GRUB 2.16's 10_linux writes, for the kernels in the scratch /boot.
fake_10_linux() {
    cat <<'S'
#!/bin/sh
U=abcd-1234
entry() { # indent title id kernel
    printf "%smenuentry '%s' --class forge_os --class gnu-linux --class os \$menuentry_id_option '%s' {\n" "$1" "$2" "$3"
    printf '%s\tload_video\n%s\tif [ x$grub_platform = xxen ]; then insmod xzio; fi\n' "$1" "$1"
    printf '%s\tlinux\t/vmlinuz-%s root=UUID=%s rw rootflags=subvol=@ cryptdevice=UUID=1:root quiet splash\n' "$1" "$4" "$U"
    printf '%s\tinitrd\t /intel-ucode.img /initramfs-%s.img\n%s}\n' "$1" "$4" "$1"
}
list=$(ls "$FORGE_START_ROOT"/boot/vmlinuz-* | sed 's,.*/vmlinuz-,,' | sort -Vr)
TOP=${TOP:-linux}; list="$TOP $(echo "$list" | grep -vx "$TOP")"
first=1
for k in $list; do
    if [ $first ]; then
        entry "" "forge-os Linux" "gnulinux-simple-$U" $k
        echo "submenu 'Advanced options for forge-os Linux' \$menuentry_id_option 'gnulinux-advanced-$U' {"
        first=
    fi
    entry "	" "forge-os Linux, with Linux $k" "gnulinux-$k-advanced-$U" $k
done
echo '}'
S
}
forge() { PATH="$R/bin:/usr/bin" "$PKG/forge-start" "$@"; }
names() { PATH="$R/bin:/usr/bin" "$R/etc/grub.d/10_forge"; }
titles() { sed -n "s/^menuentry '\([^']*\)'.*/\1/p" <<<"$1"; }
ids() { grep -o "menuentry_id_option '[^']*'" <<<"$1" | cut -d\' -f2 | tr '\n' ' '; }

# --------------------------------- Names ----------------------------------
machine names linux linux-lts
is "silent while 10_linux writes the menu" test -z "$(names)"
chmod -x "$R/etc/grub.d/10_linux"
out=$(names)
is "plain names" test "$(titles "$out")" = $'Forge OS (Linux 7.3.11)\nForge OS, spare kernel (6.18.71 LTS)'
is "ids kept" test "$(ids "$out")" = "gnulinux-simple-abcd-1234 gnulinux-linux-lts-advanced-abcd-1234 "
is "flat" hasnt "$out" "submenu "
is "kernel line unchanged" has "$out" "linux	/vmlinuz-linux-lts root=UUID=abcd-1234 rw rootflags=subvol=@ cryptdevice=UUID=1:root quiet splash"
is "a saved advanced entry still resolves" has "$out" \
    "if [ \"x\$default\" = \"xgnulinux-advanced-abcd-1234>gnulinux-linux-lts-advanced-abcd-1234\" ]; then set default='gnulinux-linux-lts-advanced-abcd-1234'; fi"
is "a saved entry of the first kernel goes to the top one" has "$out" \
    "if [ \"x\$default\" = \"xgnulinux-advanced-abcd-1234>gnulinux-linux-advanced-abcd-1234\" ]; then set default='gnulinux-simple-abcd-1234'; fi"
printf '%s\n' "$out" >"$T/m.cfg"
is "GRUB reads it" grub-script-check "$T/m.cfg"
# What saved_entry does at boot: each translated value names an entry there is.
while read -r to; do
    is "translation target $to is an entry" has "$(ids "$out")" "$to "
done < <(grep -o "set default='[^']*'" <<<"$out" | cut -d\' -f2)

for d in 1 "1>2" "Windows Boot Manager"; do
    is "a default of $d keeps GRUB's own menu" has "$(GRUB_ACTUAL_DEFAULT=$d names)" "submenu 'Advanced options"
done
is "no loading text" hasnt "$(names)" "echo"
is "a saved id is renamed" hasnt "$(GRUB_ACTUAL_DEFAULT=gnulinux-simple-abcd-1234 names)" "submenu "
is "top level kernel is first (Rekindle's choice)" test "$(titles "$(TOP=linux-lts names)")" = \
    $'Forge OS (Linux 6.18.71 LTS)\nForge OS, newest kernel (7.3.11)'
machine three linux linux-lts linux-zen
chmod -x "$R/etc/grub.d/10_linux"
is "three kernels" test "$(titles "$(names)" | LC_ALL=C sort)" = \
    $'Forge OS (Linux 7.3.11)\nForge OS, Zen kernel (7.3.9)\nForge OS, spare kernel (6.18.71 LTS)'
cat >"$R/etc/grub.d/10_linux" <<'S'
#!/bin/sh
echo "menuentry 'odd' \$menuentry_id_option 'gnulinux-simple-x' {"
echo "  linux /vmlinuz-linux"
S
chmod -x "$R/etc/grub.d/10_linux"
is "what it cannot read goes out as it is" test "$(names)" = "$(sh "$R/etc/grub.d/10_linux")"
echo 'exit 1' >"$R/etc/grub.d/10_linux"
is "a failing 10_linux stops grub-mkconfig" bash -c "! '$R/etc/grub.d/10_forge'"

# ------------------------------- Apply, undo -------------------------------
snapshot() { (cd "$R" && find boot etc -type f -printf '%m %p\n' | sort && find boot etc -type f -print0 | sort -z | xargs -0 sha256sum); }
machine undo linux linux-lts
before=$(snapshot)
forge apply >/dev/null 2>&1
is "menu has the names" grep -q "Forge OS, spare kernel (6.18.71 LTS)" "$R/boot/grub/grub.cfg"
is "theme on /boot" cmp grub/theme.txt "$R/boot/grub/themes/forge/theme.txt"
is "splash chosen" grep -qx Theme=forge "$R/etc/plymouth/plymouthd.conf"
is "other settings stay" grep -qx ShowDelay=0 "$R/etc/plymouth/plymouthd.conf"
is "images hold the splash" grep -q themes/forge/ "$R/boot/initramfs-linux-lts.img"
is "old menu recorded" test -s "$R/var/lib/forge-start/was/grub.cfg"
after=$(snapshot)
forge apply >/dev/null 2>&1
is "again changes nothing" test "$(snapshot)" = "$after"
forge undo >"$T/undo.log" 2>&1
is "undo gives back every file, byte for byte" test "$(snapshot)" = "$before"
forge apply >/dev/null 2>&1
is "an update does not put it on again" test "$(snapshot)" = "$before"
forge redo >/dev/null 2>&1
is "redo does" test "$(snapshot)" = "$after"
kernel linux-zen
forge menu >/dev/null 2>&1
is "a new kernel is named" grep -q "Forge OS, Zen kernel (7.3.9)" "$R/boot/grub/grub.cfg"
forge undo >/dev/null 2>&1
is "undo after a new kernel keeps it in the menu" grep -q "vmlinuz-linux-zen" "$R/boot/grub/grub.cfg"
is "and gives GRUB's own names" grep -q "Advanced options for forge-os Linux" "$R/boot/grub/grub.cfg"

machine removed linux linux-lts
before=$(snapshot)
forge apply >/dev/null 2>&1
forge remove >/dev/null 2>&1
is "removing the package gives it all back" test "$(snapshot)" = "$before"

machine fresh linux linux-lts
rm "$R/boot/grub/grub.cfg"
before=$(sha256sum "$R"/boot/initramfs-*)
forge boot >/dev/null 2>&1
is "the setup app: theme and names before the first menu" test -f "$R/boot/grub/themes/forge/theme.txt" -a ! -x "$R/etc/grub.d/10_linux"
is "the setup app: no start-up images made twice" test "$(sha256sum "$R"/boot/initramfs-*)" = "$before"

sed -i s/forge-os/forge/ "$R/etc/plymouth/plymouthd.conf"
forge remove >/dev/null 2>&1
is "removing from a computer set up with it leaves a splash that stays" grep -qx Theme=forge-os "$R/etc/plymouth/plymouthd.conf"

# --------------------------------- Faults ----------------------------------
machine full linux linux-lts
before=$(snapshot)
touch "$R/boot-full"
is "a full /boot does not fail the update" forge apply
is "no theme on a full /boot" test ! -e "$R/boot/grub/themes"
is "no new start-up images on a full /boot" grep -q themes/forge-os/ "$R/boot/initramfs-linux.img"
is "splash setting stays" grep -qx Theme=forge-os "$R/etc/plymouth/plymouthd.conf"

machine initfail linux linux-lts
before=$(sha256sum "$R"/boot/initramfs-* "$R/etc/plymouth/plymouthd.conf")
touch "$R/fail-mkinitcpio"
forge apply >/dev/null 2>&1
is "a failed rebuild puts images and setting back" test "$(sha256sum "$R"/boot/initramfs-* "$R/etc/plymouth/plymouthd.conf")" = "$before"
rm "$R/fail-mkinitcpio"
forge apply >/dev/null 2>&1
is "and is tried again at the next update" grep -qx Theme=forge "$R/etc/plymouth/plymouthd.conf"

machine mkfail linux linux-lts
before=$(snapshot)
touch "$R/fail-mkconfig"
forge apply >/dev/null 2>&1
is "a failed menu keeps the old one" test "$(sha256sum <"$R/boot/grub/grub.cfg")" = "$(sha256sum <"$R/var/lib/forge-start/was/grub.cfg")"
is "and GRUB's script stays on" test -x "$R/etc/grub.d/10_linux"

machine lost linux linux-lts
printf '#!/bin/sh\necho "menuentry x {\n linux /vmlinuz-linux\n}"\necho "source \\$prefix/custom.cfg"\n' >"$R/bin/x"
printf '#!/bin/sh\n"%s/bin/x" >"$2"\n' "$R" >"$R/bin/grub-mkconfig"; chmod +x "$R/bin/x"
old=$(sha256sum <"$R/boot/grub/grub.cfg")
forge apply >/dev/null 2>&1
is "a menu that lost a kernel is not taken" test "$(sha256sum <"$R/boot/grub/grub.cfg")" = "$old"

machine chosen linux
sed -i s/forge-os/spinner/ "$R/etc/plymouth/plymouthd.conf"
forge apply >/dev/null 2>&1
is "a chosen splash stays" grep -qx Theme=spinner "$R/etc/plymouth/plymouthd.conf"
machine edited linux
echo '# mine' >>"$R/usr/share/plymouth/themes/forge-os/forge-os.script"
forge apply >/dev/null 2>&1
is "a changed forge-os theme stays" grep -qx Theme=forge-os "$R/etc/plymouth/plymouthd.conf"

# The theme is named to GRUB only when it is there and nothing else was chosen.
mkdir -p "$T/cfg/grub/themes/forge"; : >"$T/cfg/grub/themes/forge/theme.txt"
# shellcheck disable=SC1090
theme_for() { (eval "$1"; . <(sed "s,/boot/grub/themes,$T/cfg/grub/themes," forge-start.cfg); echo "${GRUB_THEME:-none}"); }
is "theme set" test "$(theme_for GRUB_BACKGROUND=/boot/grub/forge-os-background.png)" != none
is "own theme kept" test "$(theme_for GRUB_THEME=/x/theme.txt)" = /x/theme.txt
is "own background kept" test "$(theme_for GRUB_BACKGROUND=/x.png)" = none
rm "$T/cfg/grub/themes/forge/theme.txt"
is "no theme, no setting" test "$(theme_for :)" = none

# The firmware's own list stays out of the menu, unless it was asked for.
bootnext_for() { (eval "$1"; . ./forge-start.cfg; echo "$GRUB_DISABLE_BOOTNEXT"); }
is "no firmware entries" test "$(bootnext_for :)" = true
is "firmware entries when asked for" test "$(bootnext_for GRUB_DISABLE_BOOTNEXT=false)" = false

# Every splash that Rekindle knows as shipped, forge-start knows too.
for h in $(sed -n '/^const OLD/,/];/p' ../../apps/rekindle/src/root/screen.rs | grep -o '[0-9a-f]\{64\}') \
    $(sha256sum ../../apps/rekindle/data/forge-os.script | cut -d' ' -f1); do
    is "shipped theme $h is known" grep -q "$h" forge-start
done

echo "forge-start: $passed passed, $failed failed"
((failed == 0))
