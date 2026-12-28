#!/usr/bin/env python3
"""End-to-end tests in QEMU, on throwaway images under de/target/crucible.

    vm/drive.py SCENARIO [--keep]     SCENARIO: erase enc beside own bios enc-bios

Boots a Forge OS ISO (as a USB stick), installs with crucible-run through
vm/guest.py, then boots the installed disk alone and asks it what it is.
Nothing outside the work folder is written, and no real device is opened."""
import base64, json, os, shutil, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
TREE = os.path.abspath(f"{HERE}/../../..")
W = f"{TREE}/de/target/crucible"
# The system's QEMU and OVMF, or a copy unpacked under de/target/crucible.
Q = "/usr" if os.path.exists("/usr/bin/qemu-system-x86_64") else f"{W}/qemu/usr"
ISO = os.environ.get("FORGE_ISO", "/home/doomedl/Projects/forge-os/out/forge-os-3.0-2026.11.14-x86_64.iso")
ENV = dict(os.environ, TMPDIR=f"{W}/run", **({} if Q == "/usr" else {"LD_LIBRARY_PATH": f"{Q}/lib"}))

scenario = sys.argv[1]
bios = scenario.endswith("bios")
encrypt = scenario.startswith("enc")
run = f"{W}/run/{scenario}"
# The disk's bus, so that each kind is tried once.
BUS = {"erase": "nvme", "enc": "virtio", "beside": "nvme", "own": "virtio", "bios": "sata", "enc-bios": "virtio"}[scenario]


def image(path, size):
    subprocess.run([f"{Q}/bin/qemu-img", "create", "-q", "-f", "raw", path, size], check=True, env=ENV)


def disk(path, serial, bus, n):
    d = ["-drive", f"if=none,id=d{n},format=raw,cache=none,discard=unmap,file={path}"]
    dev = {"nvme": f"nvme,drive=d{n},serial={serial}", "virtio": f"virtio-blk-pci,drive=d{n},serial={serial}",
           "sata": f"ide-hd,drive=d{n},serial={serial},model=ForgeTestSATA"}[bus]
    return d + ["-device", dev]


def qemu(extra, mon, boot_log):
    args = [f"{Q}/bin/qemu-system-x86_64", "-enable-kvm", "-machine", "q35", "-cpu", "host", "-smp", "3", "-m", "2048",
            "-L", f"{Q}/share/qemu", "-L", f"{Q}/share/seabios", "-display", "none", "-vga", "std", "-nic", "none", "-no-reboot",
            "-qmp", f"unix:{mon},server=on,wait=off", "-serial", f"file:{boot_log}"]
    if not bios:
        args += ["-drive", f"if=pflash,format=raw,readonly=on,file={Q}/share/edk2/x64/OVMF_CODE.4m.fd",
                 "-drive", f"if=pflash,format=raw,file={run}/vars.fd"]
    return subprocess.Popen(args + extra, env=ENV)


class Qmp:
    def __init__(self, path):
        for _ in range(100):
            try:
                self.s = socket.socket(socket.AF_UNIX)
                self.s.connect(path)
                break
            except OSError:
                time.sleep(0.2)
        self.f = self.s.makefile("rw")
        self.f.readline()
        self.cmd("qmp_capabilities")

    def cmd(self, execute, **arguments):
        self.f.write(json.dumps({"execute": execute, "arguments": arguments}) + "\n")
        self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if "return" in r or "error" in r:
                return r

    def type(self, text):
        for c in text:
            keys = ["shift", c.lower()] if c.isupper() else [{"-": "minus", " ": "spc", "\n": "ret"}.get(c, c)]
            self.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in keys], **{"hold-time": 40})
            time.sleep(0.06)

    def shot(self, path):
        self.cmd("screendump", filename=path, format="png")


def serial_shell(path):
    s = socket.socket(socket.AF_UNIX)
    for _ in range(100):
        try:
            s.connect(path)
            return s
        except OSError:
            time.sleep(0.2)
    raise SystemExit("no serial")


def read_until(s, marker, seconds, log):
    seen, end = b"", time.time() + seconds
    s.settimeout(5)
    while time.time() < end:
        try:
            chunk = s.recv(65536)
        except socket.timeout:
            continue
        if not chunk:
            break
        log.write(chunk)
        log.flush()
        seen = (seen + chunk)[-100000:]
        for line in chunk.split(b"\n"):
            if b"GUEST" in line:
                print(line.decode(errors="replace").strip(), flush=True)
        if marker in seen:
            return True
    return False


def loader(cmdline):
    """How the ISO's own kernel is started with our test words on its command
    line. This OVMF ignores -kernel, so UEFI goes through a little boot disk."""
    if bios:
        return ["-kernel", f"{W}/iso/forge/boot/x86_64/vmlinuz-linux", "-initrd", f"{W}/iso/forge/boot/x86_64/initramfs-linux.img",
                "-append", " ".join(cmdline)]
    with open(f"{run}/grub.cfg", "w") as f:
        f.write("search --no-floppy --file /vmlinuz --set=root\n"
                f"linux /vmlinuz {' '.join(cmdline)}\ninitrd /initrd\nboot\n")
    subprocess.run(["grub-mkstandalone", "-O", "x86_64-efi", "-o", f"{run}/loader.efi", f"boot/grub/grub.cfg={run}/grub.cfg"], check=True, env=ENV)
    with open(f"{run}/loader.img", "wb") as f:
        f.truncate(384 << 20)
    subprocess.run(["mkfs.fat", "-F", "32", f"{run}/loader.img"], check=True, capture_output=True)
    for args in (["mmd", "::EFI", "::EFI/BOOT"], ["mcopy", f"{run}/loader.efi", "::EFI/BOOT/BOOTX64.EFI"],
                 ["mcopy", f"{W}/iso/forge/boot/x86_64/vmlinuz-linux", "::vmlinuz"],
                 ["mcopy", f"{W}/iso/forge/boot/x86_64/initramfs-linux.img", "::initrd"]):
        subprocess.run([args[0], "-i", f"{run}/loader.img", *args[1:]], check=True)
    return ["-drive", f"if=none,id=ldr,format=raw,file={run}/loader.img", "-device", "virtio-blk-pci,drive=ldr,serial=LOADER,bootindex=0"]


def install():
    cmdline = open(f"{W}/iso/loader/entries/01-archiso-linux.conf").read().split("options", 1)[1].split()
    cmdline = [c for c in cmdline if c not in ("quiet", "splash")]
    cmdline += ["console=tty0", "console=ttyS0", "systemd.unit=multi-user.target", "systemd.debug_shell=ttyS1", "systemd.mask=pacman-init.service", "plymouth.enable=0", "loglevel=6",
                "nowatchdog", "modprobe.blacklist=iTCO_wdt"]
    extra = loader(cmdline) + ["-serial", f"unix:{run}/shell.sock,server=on,wait=off",
             "-virtfs", f"local,path={W}/share,mount_tag=host,security_model=none",
             # The live medium, as a USB stick. Writes to it are thrown away.
             "-device", "usb-ehci", "-drive", f"if=none,id=stick,format=raw,snapshot=on,cache=none,file={ISO}", "-device", "usb-storage,drive=stick,removable=on"]
    size = "160G" if scenario == "beside" else "64G"
    image(f"{run}/disk.img", size)
    image(f"{run}/other.img", "30G")
    extra += disk(f"{run}/disk.img", "TARGET1", BUS, 0) + disk(f"{run}/other.img", "BYSTANDER", "virtio", 1)
    before = os.stat(f"{run}/other.img").st_mtime_ns
    vm = qemu(extra, f"{run}/mon.sock", f"{run}/live-boot.log")
    ok = False
    try:
        s = serial_shell(f"{run}/shell.sock")
        with open(f"{run}/live-shell.log", "wb") as log:
            for _ in range(60):
                time.sleep(5)
                s.sendall(b"\necho READY-$((6*7))\n")
                if read_until(s, b"READY-42", 3, log):
                    break
            s.sendall(b"stty -echo; mkdir -p /mnt/host && mount -t 9p -o trans=virtio,msize=1048576 host /mnt/host && udevadm settle && python3 /mnt/host/guest.py "
                      + scenario.encode() + b"; echo DONE-$((6*7))\n")
            read_until(s, b"DONE-42", 2400, log)
        text = open(f"{run}/live-shell.log", errors="replace").read()
        ok = "GUEST ALL-OK" in text
        s.sendall(b"sync; poweroff\n")
        vm.wait(timeout=120)
    finally:
        if vm.poll() is None:
            vm.kill()
    untouched = os.stat(f"{run}/other.img").st_mtime_ns == before
    print("HOST bystander disk untouched:", untouched)
    return ok and untouched


REPORT = """[Unit]
Description=Crucible test report
After=multi-user.target
[Service]
Type=oneshot
StandardOutput=tty
StandardError=tty
TTYPath=/dev/ttyS0
ExecStart=/bin/bash -c 'echo; echo REPORT-BEGIN; cat /proc/cmdline; findmnt -rn -t btrfs,ext4,vfat -o TARGET,SOURCE,FSTYPE; lsblk -rn -o NAME,TYPE,FSTYPE,MOUNTPOINT; id asha; echo "root: $$(passwd -S root)"; cat /etc/hostname /etc/locale.conf /etc/vconsole.conf; readlink /etc/localtime; getent passwd liveuser || echo no-liveuser; pacman -Qq calamares 2>/dev/null || echo no-calamares; swapon --noheadings; systemctl is-enabled sddm NetworkManager; ls /home; cat /home/asha/keepme.txt 2>/dev/null; echo "failed units: $$(systemctl --failed --no-legend --plain | cut -d" " -f1 | tr "\\n" " ")"; echo REPORT-END'
"""


def credential(name, text):
    return ["-smbios", f"type=11,value=io.systemd.credential.binary:{name}={base64.b64encode(text.encode()).decode()}"]


def boot(windows=False, tag="boot", password=None):
    """Boots the installed disk alone. `windows` picks the menu's last entry,
    Windows, whose loader here is the UEFI shell."""
    extra = disk(f"{run}/disk.img", "TARGET1", BUS, 0)
    extra += credential("systemd.extra-unit.crucible-report.service", REPORT)
    extra += credential("systemd.unit-dropin.multi-user.target", "[Unit]\nWants=crucible-report.service\n")
    log = f"{run}/{tag}.log"
    vm = qemu(extra, f"{run}/mon-{tag}.sock", log)
    q = Qmp(f"{run}/mon-{tag}.sock")
    wanted = "UEFI Interactive Shell" if windows else "REPORT-END"
    ok = False
    try:
        if windows:
            # End, over and over: whenever the menu appears it takes one, which
            # stops its countdown on the last entry.
            for _ in range(40):
                q.cmd("send-key", keys=[{"type": "qcode", "data": "end"}])
                time.sleep(0.4)
            q.shot(f"{W}/shots/{scenario}-{tag}-menu.png")
            q.cmd("send-key", keys=[{"type": "qcode", "data": "ret"}])
        start = time.time()
        typed = 0
        while time.time() - start < 240 and vm.poll() is None:
            time.sleep(3)
            if password and time.time() - start > 25 + typed * 45 and typed < 3:
                q.shot(f"{W}/shots/{scenario}-{tag}-unlock.png")
                q.type(password + "\n")
                typed += 1
            if wanted in open(log, errors="replace").read():
                ok = True
                break
        time.sleep(15)
        q.shot(f"{W}/shots/{scenario}-{tag}.png")
    finally:
        vm.kill()
        vm.wait()
    text = open(log, errors="replace").read()
    if "REPORT-BEGIN" in text:
        print(text[text.index("REPORT-BEGIN"): text.index("REPORT-END") + 10 if "REPORT-END" in text else None].replace("\r", ""))
    return ok


def main():
    os.makedirs(f"{W}/shots", exist_ok=True)
    os.makedirs(f"{W}/share", exist_ok=True)
    shutil.rmtree(run, ignore_errors=True)
    os.makedirs(run)
    for name in ("crucible-core", "crucible-run"):
        shutil.copy2(f"{TREE}/apps/crucible/build/cargo/release/{name}", f"{W}/share/{name}")
    shutil.copy2(f"{HERE}/guest.py", f"{W}/share/guest.py")
    if not bios:
        shutil.copy(f"{Q}/share/edk2/x64/OVMF_VARS.4m.fd", f"{run}/vars.fd")
    ok = install()
    print(f"RESULT {scenario} install: {'PASS' if ok else 'FAIL'}")
    if ok:
        booted = boot(password="Stillwater9x" if encrypt else None)
        print(f"RESULT {scenario} boot: {'PASS' if booted else 'FAIL'}")
        if booted and scenario == "beside":
            booted = boot(windows=True, tag="windows")
            print(f"RESULT {scenario} start Windows from the menu: {'PASS' if booted else 'FAIL'}")
        if booted and encrypt:
            key = open(f"{W}/share/out-{scenario}.key").read()
            booted = boot(tag="recovery", password=key)
            print(f"RESULT {scenario} boot with recovery key: {'PASS' if booted else 'FAIL'}")
    if "--keep" not in sys.argv:
        for f in ("disk.img", "other.img"):
            os.path.exists(f"{run}/{f}") and os.remove(f"{run}/{f}")


main()
