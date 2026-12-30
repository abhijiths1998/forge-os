#!/usr/bin/env bash
# Runs the machine vm/build.sh made until its script is done. Pictures go to
# DIR/shots, the serial line to DIR/serial.log.
#   vm/run.sh DIR
set -euo pipefail
D=$(realpath "${1:?the folder vm/build.sh made}")
mkdir -p "$D/shots"
rm -f "$D"/mon.in "$D"/mon.out
mkfifo "$D/mon.in" "$D/mon.out"
: >"$D/serial.log"
exec 7<>"$D/mon.in" 8<>"$D/mon.out"
cat <&8 >/dev/null &
drain=$!
qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 1536 -display none -vga std -nic none \
    -kernel "$D/vmlinuz-linux" -initrd "$D/initramfs-linux.img" \
    -append "root=/dev/vda rw console=ttyS0 loglevel=3 systemd.mask=serial-getty@ttyS0.service" \
    -drive file="$D/disk.img",format=raw,if=virtio -serial "file:$D/serial.log" -monitor "pipe:$D/mon" &
qemu=$!
trap 'kill $qemu $drain 2>/dev/null || true' EXIT
seen=0
deadline=$((SECONDS + ${VM_LIMIT:-900}))
while ((SECONDS < deadline)) && kill -0 $qemu 2>/dev/null; do
    sleep 0.5
    total=$(wc -l <"$D/serial.log")
    while ((seen < total)); do
        seen=$((seen + 1))
        line=$(sed -n "${seen}p" "$D/serial.log" | tr -d '\r')
        case $line in
        "VMKEY "*)
            for k in ${line#VMKEY }; do echo "sendkey $k" >&7; sleep 0.12; done
            ;;
        "VMSHOT "*) echo "screendump $D/shots/${line#VMSHOT }.png -f png" >&7 ;;
        "VMTEST "*) echo "$line" ;;
        esac
    done
    if grep -aq "^VMTEST done" "$D/serial.log"; then break; fi
done
sleep 3
grep -aq "^VMTEST done" "$D/serial.log" && ! grep -aq "^VMTEST FAIL" "$D/serial.log"
