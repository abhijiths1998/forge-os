#!/usr/bin/env bash
# Runs the machine vm/build.sh made until its script is done. Pictures go to
# DIR/shots, the serial line to DIR/serial.log.
#   vm/run.sh DIR
# VM_FROM=again skips to the later cases (expired password, lock, crashes),
# VM_FROM=crash to the crashes alone, VM_FROM=deadline to the outer deadline,
# VM_FROM=loop to "crash at the first key"
# alone, VM_RUNS times (20) in one boot (raise VM_LIMIT, seconds).
# VM_HEADS=2 gives it a second screen (pictures of it are NAME-2.png).
set -euo pipefail
D=$(realpath "${1:?the folder vm/build.sh made}")
mkdir -p "$D/shots"
rm -f "$D"/mon.in "$D"/mon.out
mkfifo "$D/mon.in" "$D/mon.out"
: >"$D/serial.log"
exec 7<>"$D/mon.in" 8<>"$D/mon.out"
cat <&8 >/dev/null &
drain=$!
screen=(-vga std) video="" head=""
if [[ ${VM_HEADS:-1} == 2 ]]; then
    screen=(-vga none -device virtio-vga,id=vga,max_outputs=2)
    video="video=Virtual-1:1280x800e video=Virtual-2:1280x800e"
    head=vga
fi
qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 1536 -display none "${screen[@]}" -nic none \
    -kernel "$D/vmlinuz-linux" -initrd "$D/initramfs-linux.img" \
    -append "root=/dev/vda rw console=ttyS0 loglevel=3 systemd.mask=serial-getty@ttyS0.service $video vmtest.from=${VM_FROM:-} vmtest.runs=${VM_RUNS:-20}" \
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
        "VMSHOT "*)
            name=${line#VMSHOT }
            echo "screendump $D/shots/$name.png -f png ${head:+$head 0}" >&7
            [[ -z $head ]] || echo "screendump $D/shots/$name-2.png -f png $head 1" >&7
            ;;
        "VMTEST "*) echo "$line" ;;
        esac
    done
    if grep -aq "^VMTEST done" "$D/serial.log"; then break; fi
done
sleep 3
grep -aq "^VMTEST done" "$D/serial.log" && ! grep -aq "^VMTEST FAIL" "$D/serial.log"
