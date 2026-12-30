#!/usr/bin/env bash
# The start menu in a small virtual machine, away from the desktop:
#   preview.sh OUT.png [WIDTHxHEIGHT] [KEYS…]     keys: down, up, ret (QEMU's names)
set -euo pipefail
cd "$(dirname "$0")"
out=$(realpath -m "$1"); size=${2:-1920x1080}; shift; shift || true
T=$(mktemp -d); q=""; trap 'kill $q 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T/esp/EFI/BOOT" "$T/esp/theme"; cp grub/* "$T/esp/theme"
cat >"$T/esp/grub.cfg" <<C
insmod all_video
insmod gfxterm
insmod gfxmenu
insmod jpeg
insmod png
set gfxmode=$size
$(for f in grub/*.pf2; do echo "loadfont /theme/${f##*/}"; done)
terminal_output gfxterm
set theme=/theme/theme.txt
set timeout=5
menuentry 'Forge OS (Linux 7.3.11)' { sleep 1; }
menuentry 'Forge OS, spare kernel (Linux 6.18.71 LTS)' { sleep 1; }
menuentry 'Firmware settings (BIOS)' { sleep 1; }
${EXTRA:-}
C
echo 'insmod part_msdos; insmod fat; search --no-floppy --file --set=root /theme/theme.txt; configfile ($root)/grub.cfg' >"$T/start.cfg"
grub-mkstandalone -O x86_64-efi -o "$T/esp/EFI/BOOT/BOOTX64.EFI" --install-modules="all_video gfxterm gfxmenu jpeg png fat part_msdos part_gpt search search_fs_file configfile normal sleep font regexp echo test" "boot/grub/grub.cfg=$T/start.cfg"
cp /usr/share/edk2/x64/OVMF_VARS.4m.fd "$T/vars.fd"
mkfifo "$T/m.in" "$T/m.out"; cat "$T/m.out" >/dev/null &
qemu-system-x86_64 -enable-kvm -machine q35 -m 512 -display none -device VGA,xres="${size%x*}",yres="${size#*x}",vgamem_mb=64 -monitor "pipe:$T/m" -nic none \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd -drive if=pflash,format=raw,file="$T/vars.fd" \
    -drive file="fat:rw:$T/esp",format=raw,if=virtio 2>"$T/err" & q=$!
exec 3>"$T/m.in"
sleep "${WAIT:-6}"
for k in "$@"; do echo "sendkey $k" >&3; sleep 0.4; done
echo "screendump $out -f png" >&3; sleep 1; ls -la "$out"
