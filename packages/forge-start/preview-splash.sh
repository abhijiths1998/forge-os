#!/usr/bin/env bash
# The splash in a small virtual machine with the real kernel and plymouthd, away
# from the desktop. Pictures: DIR/boot.png password.png typed.png update.png
#   preview-splash.sh DIR [WIDTHxHEIGHT]
set -euo pipefail
cd "$(dirname "$0")"
out=$(realpath -m "$1"); size=${2:-1920x1080}; mkdir -p "$out"
T=$(mktemp -d); q=""; trap 'kill $q 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T"/{share,etc,init/hooks,init/install}
cp -r plymouth "$T/share/forge"
printf '[Daemon]\nTheme=forge\nShowDelay=0\n' >"$T/etc/plymouthd.conf"
cat >"$T/init/install/splashtest" <<'I'
build() { add_runscript; add_module virtio_gpu; }
I
cat >"$T/init/hooks/splashtest" <<'I'
run_hook() {
    say() { echo "STAGE $1" >/dev/ttyS0; }
    plymouth --ping && echo "plymouthd runs" >/dev/ttyS0
    sleep 3; say boot; sleep 2
    plymouth ask-for-password --prompt="Please enter passphrase for disk Forge (root):" >/tmp/pw &
    sleep 2; say password; sleep 5
    echo "typed: $(cat /tmp/pw | wc -c) characters" >/dev/ttyS0
    plymouth change-mode --system-upgrade; plymouth system-update --progress=62
    plymouth display-message --text="building the graphics driver"
    sleep 3; say update; sleep 3; poweroff -f
}
I
echo 'MODULES=(virtio_gpu) HOOKS=(base udev plymouth splashtest) COMPRESSION=cat' | tr ' ' ' ' | sed 's/) /)\n/g' >"$T/mk.conf"
kv=$(ls /usr/lib/modules | sort -V | tail -1)
bwrap --dev-bind / / --overlay-src /usr/share/plymouth/themes --overlay-src "$T/share" --ro-overlay /usr/share/plymouth/themes --ro-bind "$T/etc/plymouthd.conf" /etc/plymouth/plymouthd.conf \
    mkinitcpio -c "$T/mk.conf" -D "$T/init" -D /usr/lib/initcpio -k "$kv" -g "$T/initrd" >"$T/mk.log" 2>&1 || { tail -5 "$T/mk.log"; [[ -s $T/initrd ]]; }
mkfifo "$T/m.in" "$T/m.out"; cat "$T/m.out" >/dev/null &
: >"$T/serial"
qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -m 1024 -display none -nic none -device virtio-gpu-pci,xres="${size%x*}",yres="${size#*x}" -vga none \
    -monitor "pipe:$T/m" -serial "file:$T/serial" -serial "file:$out/debug.log" -kernel "/usr/lib/modules/$kv/vmlinuz" -initrd "$T/initrd" -append "quiet splash console=tty0 plymouth.debug=stream:/dev/ttyS1" 2>"$T/err" & q=$!
exec 3>"$T/m.in"
for s in boot password update; do
    for ((i = 0; i < 200; i++)); do grep -q "STAGE $s" "$T/serial" && break; kill -0 $q 2>/dev/null || break; sleep 0.1; done
    echo "screendump $out/$s.png -f png" >&3; sleep 0.4
    if [[ $s == password ]]; then
        for c in f o r g e 1 2; do echo "sendkey $c" >&3; sleep 0.15; done; sleep 0.3
        echo "screendump $out/typed.png -f png" >&3; sleep 0.4; echo "sendkey ret" >&3
    fi
done
sleep 0.5; cat "$T/serial" "$T/err" | tail -12; ls "$out"
