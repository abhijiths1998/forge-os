#!/usr/bin/env bash
# Runs the test machine until its script says done or fails. It restarts it
# after a power-off, and pulls the plug when nothing has happened for two
# minutes (a system that does not start) and once while pacman installs.
#   vm/run.sh DIR PORT
set -euo pipefail
D=$(realpath "${1:?the folder vm/build.sh made}")
PORT=${2:?the port given to vm/build.sh}
free_mb=$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)
((free_mb >= 6000)) || { echo "only $free_mb MB free; a test machine needs 6000" >&2; exit 1; }
! pgrep -f '^/usr/bin/qemu-system|^qemu-system' >/dev/null || { echo "another virtual machine is running" >&2; exit 1; }
cp /usr/share/edk2/x64/OVMF_VARS.4m.fd "$D/vars.fd"
# The feed, on this computer only; the machine reaches it as 10.0.2.2.
python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$D/feed" >"$D/http.log" 2>&1 &
http=$!
qemu=""
trap 'kill $http $qemu 2>/dev/null || true' EXIT
log="$D/serial.log"
: >"$log"
: >"$D/boot.log"
start() {
    qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 2048 -display none -monitor none \
        -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
        -drive if=pflash,format=raw,file="$D/vars.fd" \
        -drive file="$D/esp.img",format=raw,if=virtio -drive file="$D/disk.img",format=raw,if=virtio \
        -nic user,model=virtio-net-pci -serial "file:$D/boot.log" &
    qemu=$!
}
pulled=0 quiet=0 size=0 boots=1
start
deadline=$((SECONDS + ${VM_LIMIT:-1500}))
while ((SECONDS < deadline)); do
    sleep 1
    now=$(stat -c %s "$D/boot.log" 2>/dev/null || echo 0)
    if ((now == size)); then quiet=$((quiet + 1)); else quiet=0 size=$now; fi
    again=""
    if ! kill -0 "$qemu" 2>/dev/null; then
        grep -aqE "VMTEST (FAIL|done)" "$D/boot.log" && break
        again="the machine powered off"
    elif ((!pulled)) && grep -aq "installing, and the power will go" "$log" "$D/boot.log" &&
        cat "$log" "$D/boot.log" | sed -n '/installing, and the power will go/,$p' | grep -aqE "(upgrading|installing) (hearth|linux)"; then
        pulled=1 again="POWER CUT while pacman was writing"
    elif ((quiet > 100)); then
        again="nothing for 100 seconds: somebody pulls the plug"
    fi
    if [[ -n $again ]]; then
        kill -9 "$qemu" 2>/dev/null || true
        wait "$qemu" 2>/dev/null || true
        cat "$D/boot.log" >>"$log"
        echo "HARNESS $again" | tee -a "$log"
        : >"$D/boot.log"
        ((++boots < 40)) || break
        sleep 1
        quiet=0 size=0
        start
    fi
done
cat "$D/boot.log" >>"$log"
grep -a -E "VMTEST|HARNESS" "$log" | tr -d '\r'
if grep -aq "VMTEST done" "$log"; then
    # Passed: only the logs and the package cache are worth their room.
    # Packages bring directories that even their owner may not write to.
    chmod -R u+rwX -- "${D:?}/pool" 2>/dev/null || true
    rm -rf -- "${D:?}/disk.img" "${D:?}/esp.img" "${D:?}/esp" "${D:?}/boot" "${D:?}/pool" "${D:?}/pkg"
else
    exit 1
fi
