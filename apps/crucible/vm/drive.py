#!/usr/bin/env python3
"""End-to-end tests in QEMU, on throwaway images under de/target/crucible.

    vm/drive.py SCENARIO [--keep]     SCENARIO: erase enc beside own bios enc-bios enc-de enc-fr
                                                online enc-rtx usb cut

enc-de and enc-fr lock the disk with a password whose keys differ from a US
keyboard, and unlock it by pressing the keys such a keyboard has them on, once
at the start-up screen and once without it (the console's own keymap).

online and enc-rtx have the internet and add programs during setup; enc-rtx
also pretends an RTX 2050 is there. usb installs onto a USB disk while the
desktop's automounter runs. cut pulls the plug in the middle of the copying and
then installs again.

    vm/drive.py secureboot     Secure Boot turned on in the VM's firmware: the
                               setup must refuse, and write nothing.
    vm/drive.py ui             boots the live stick to its desktop, with the built
                               package in the share folder, and waits; vm/ctl.py
                               drives it by hand (screens, pointer, root shell)
    vm/drive.py ui-disk        the same, booting what was installed
    FORGE_TWO_SCREENS=1        with a second screen socket (Virtual-2), plugged in with
                               echo on > /sys/class/drm/card0-Virtual-2/status

Boots a Forge OS ISO (as a USB stick), installs with crucible-run through
vm/guest.py, then boots the installed disk alone and asks it what it is.
Nothing outside the work folder is written, and no real device is opened."""
import base64, hashlib, json, os, re, shutil, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
TREE = os.path.abspath(f"{HERE}/../../..")
W = f"{TREE}/de/target/crucible"
# The system's QEMU and OVMF, or a copy unpacked under de/target/crucible.
Q = "/usr" if os.path.exists("/usr/bin/qemu-system-x86_64") else f"{W}/qemu/usr"
ISO = os.environ.get("FORGE_ISO", "/home/doomedl/Projects/forge-os/out/forge-os-3.0-2026.11.14-x86_64.iso")
ENV = dict(os.environ, TMPDIR=f"{W}/run", **({} if Q == "/usr" else {"LD_LIBRARY_PATH": f"{Q}/lib"}))

# "beside-busy": the same, with the device manager kept at work throughout.
scenario = sys.argv[1].removesuffix("-busy")
bios = scenario.endswith("bios")
encrypt = scenario.startswith("enc")
# (keyboard, password): the same pair is in guest.py.
LAYOUT, PASSWORD = {"enc-de": ("de", "Yz-zy:#/?@9"), "enc-fr": ("fr", "Yz-aq:#/?@9m")}.get(scenario, ("us", "Stillwater9x"))
run = f"{W}/run/{sys.argv[1]}"
# The disk's bus, so that each kind is tried once.
BUS = {"erase": "nvme", "enc": "virtio", "beside": "nvme", "own": "virtio", "bios": "sata", "enc-bios": "virtio", "enc-de": "virtio", "enc-fr": "virtio", "secureboot": "virtio", "ui": "nvme", "ui-disk": "nvme", "online": "nvme", "enc-rtx": "nvme", "usb": "usb", "cut": "nvme"}[scenario]
secure = scenario == "secureboot"
network = scenario in ("online", "enc-rtx")
desktop = scenario.startswith("ui")
if scenario == "ui-disk":
    run = f"{W}/run/ui"


def image(path, size):
    subprocess.run([f"{Q}/bin/qemu-img", "create", "-q", "-f", "raw", path, size], check=True, env=ENV)


def disk(path, serial, bus, n):
    d = ["-drive", f"if=none,id=d{n},format=raw,cache=none,discard=unmap,file={path}"]
    dev = {"nvme": f"nvme,drive=d{n},serial={serial}", "virtio": f"virtio-blk-pci,drive=d{n},serial={serial}",
           "sata": f"ide-hd,drive=d{n},serial={serial},model=ForgeTestSATA",
           "usb": f"usb-storage,bus=xhci.0,drive=d{n},serial={serial},removable=on"}[bus]
    return (["-device", "qemu-xhci,id=xhci"] if bus == "usb" else []) + d + ["-device", dev]


def qemu(extra, mon, boot_log):
    code = f"{Q}/share/edk2/x64/OVMF_CODE{'.secboot' if secure else ''}.4m.fd"
    machine = ["-machine", "q35,smm=on", "-global", "driver=cfi.pflash01,property=secure,value=on"] if secure else ["-machine", "q35"]
    args = [f"{Q}/bin/qemu-system-x86_64", "-enable-kvm", *machine, "-cpu", "host", "-smp", "3", "-m", "3072" if desktop else "2048",
            "-L", f"{Q}/share/qemu", "-L", f"{Q}/share/seabios", "-display", "none", *(["-vga", "none", "-device", "virtio-vga,max_outputs=2"] if os.environ.get("FORGE_TWO_SCREENS") else ["-vga", "virtio" if desktop else "std"]), "-nic", "user,model=virtio-net-pci" if network else "none", "-no-reboot",
            "-qmp", f"unix:{mon},server=on,wait=off", "-serial", f"file:{boot_log}"]
    if not bios:
        args += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}",
                 "-drive", f"if=pflash,format=raw,file={run}/vars.fd"]
    return subprocess.Popen(args + extra, env=ENV)


def keys_of(layout):
    """Which keys to press for each character on `layout`, from the same XKB
    data the desktop uses: {character: [key, ...]}."""
    text = subprocess.run(["xkbcli", "compile-keymap", "--layout", layout], capture_output=True, text=True, check=True).stdout
    codes = {n: int(v) - 8 for n, v in re.findall(r"<([\w+-]+)>\s*=\s*(\d+);", text)}
    names = dict(zip("exclam quotedbl numbersign dollar percent ampersand apostrophe parenleft parenright asterisk plus comma minus period slash colon semicolon less equal greater question at underscore space".split(), "!\"#$%&'()*+,-./:;<=>?@_ "))
    found = {}
    for name, body in re.findall(r"key\s+<([\w+-]+)>\s*\{(.*?)\};", text, re.S):
        code = codes.get(name, 0)
        symbols = re.search(r"(?:symbols\[[^\]]*\]\s*=\s*)?\[([^\]]*)\]", body)
        if not (2 <= code <= 57 or code == 86) or not symbols:
            continue
        for level, sym in enumerate(s.strip() for s in symbols.group(1).split(",")):
            c = sym if len(sym) == 1 and sym.isalnum() else names.get(sym)
            if c and level < 4 and (c not in found or (level, code) < found[c]):
                found[c] = (level, code)
    held = [[], ["shift"], ["alt_r"], ["shift", "alt_r"]]
    number = lambda n: {"type": "number", "data": n}
    out = {c: [{"type": "qcode", "data": k} for k in held[level]] + [number(code)] for c, (level, code) in found.items()}
    out["\n"] = [{"type": "qcode", "data": "ret"}]
    return out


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

    def type(self, text, layout="us"):
        keys = keys_of(layout)
        for c in text:
            self.cmd("send-key", keys=keys[c], **{"hold-time": 40})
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
    if secure:
        return uki_disk(cmdline)
    if bios:
        return ["-kernel", f"{W}/iso/forge/boot/x86_64/vmlinuz-linux", "-initrd", f"{W}/iso/forge/boot/x86_64/initramfs-linux.img",
                "-append", " ".join(cmdline)]
    with open(f"{run}/grub.cfg", "w") as f:
        f.write("search --no-floppy --file /vmlinuz --set=root\n"
                f"linux /vmlinuz {' '.join(cmdline)}\ninitrd /initrd\nboot\n")
    subprocess.run(["grub-mkstandalone", "-O", "x86_64-efi", "-o", f"{run}/loader.efi", f"boot/grub/grub.cfg={run}/grub.cfg"], check=True, env=ENV)
    return loader_disk([(f"{run}/loader.efi", "::EFI/BOOT/BOOTX64.EFI"), (f"{W}/iso/forge/boot/x86_64/vmlinuz-linux", "::vmlinuz"),
                        (f"{W}/iso/forge/boot/x86_64/initramfs-linux.img", "::initrd")])


def uki_disk(cmdline):
    """A boot disk whose loader is one file holding the ISO's kernel, initramfs
    and command line, so that signing that file is all Secure Boot needs."""
    stub = "/usr/lib/systemd/boot/efi/linuxx64.efi.stub"
    with open(f"{run}/cmdline", "w") as f:
        f.write(" ".join(cmdline) + "\0")
    out = subprocess.run(["objdump", "-h", "-p", stub], capture_output=True, text=True, check=True).stdout
    align = int(re.search(r"SectionAlignment\s+([0-9a-f]+)", out).group(1), 16)
    base = int(re.search(r"ImageBase\s+([0-9a-f]+)", out).group(1), 16)
    end = max(int(size, 16) + int(vma, 16) for size, vma in re.findall(r"^\s*\d+\s+\S+\s+([0-9a-f]+)\s+([0-9a-f]+)", out, re.M))
    at = max(end, base)
    args = ["objcopy"]
    for name, path in ((".cmdline", f"{run}/cmdline"), (".linux", f"{W}/iso/forge/boot/x86_64/vmlinuz-linux"),
                       (".initrd", f"{W}/iso/forge/boot/x86_64/initramfs-linux.img")):
        at = -(-at // align) * align
        args += ["--add-section", f"{name}={path}", "--set-section-flags", f"{name}=data,load,readonly", "--change-section-vma", f"{name}={at:#x}"]
        at += os.path.getsize(path)
    subprocess.run([*args, stub, f"{run}/loader.efi"], check=True)
    return loader_disk([(f"{run}/loader.efi", "::EFI/BOOT/BOOTX64.EFI")])


def loader_disk(files):
    with open(f"{run}/loader.img", "wb") as f:
        f.truncate(384 << 20)
    subprocess.run(["mkfs.fat", "-F", "32", f"{run}/loader.img"], check=True, capture_output=True)
    for args in (["mmd", "::EFI", "::EFI/BOOT"], *(["mcopy", a, b] for a, b in files)):
        subprocess.run([args[0], "-i", f"{run}/loader.img", *args[1:]], check=True)
    return ["-drive", f"if=none,id=ldr,format=raw,file={run}/loader.img", "-device", "virtio-blk-pci,drive=ldr,serial=LOADER,bootindex=0"]


def live():
    """The live stick's command line and drives."""
    cmdline = open(f"{W}/iso/loader/entries/01-archiso-linux.conf").read().split("options", 1)[1].split()
    cmdline = [c for c in cmdline if c not in ("quiet", "splash")]
    cmdline += ["console=tty0", "console=ttyS0", "systemd.debug_shell=ttyS1", "plymouth.enable=0", "loglevel=6", "nowatchdog", "modprobe.blacklist=iTCO_wdt"]
    if not desktop:
        cmdline += ["systemd.unit=multi-user.target", "systemd.mask=pacman-init.service"]
    extra = loader(cmdline) + ["-serial", f"unix:{run}/shell.sock,server=on,wait=off",
             "-virtfs", f"local,path={W}/share,mount_tag=host,security_model=none",
             # The live medium, as a USB stick. Writes to it are thrown away.
             "-device", "usb-ehci", "-drive", f"if=none,id=stick,format=raw,snapshot=on,cache=none,file={ISO}", "-device", "usb-storage,drive=stick,removable=on"]
    size = "160G" if scenario == "beside" else "64G"
    if os.path.exists(f"{run}/disk.img"):
        return extra + disk(f"{run}/disk.img", "TARGET1", BUS, 0) + disk(f"{run}/other.img", "BYSTANDER", "virtio", 1)
    image(f"{run}/disk.img", size)
    image(f"{run}/other.img", "30G")
    return extra + disk(f"{run}/disk.img", "TARGET1", BUS, 0) + disk(f"{run}/other.img", "BYSTANDER", "virtio", 1)


def session(extra, what, boot_log="live", cut=None):
    """Boots `extra` and runs guest.py `what` in it; whether all went well.
    `cut` pulls the plug once those words are seen: whether they were."""
    before = os.stat(f"{run}/other.img").st_mtime_ns
    vm = qemu(extra, f"{run}/mon.sock", f"{run}/{boot_log}-boot.log")
    ok = False
    try:
        s = serial_shell(f"{run}/shell.sock")
        with open(f"{run}/{boot_log}-shell.log", "wb") as log:
            for _ in range(60):
                time.sleep(5)
                s.sendall(b"\necho READY-$((6*7))\n")
                if read_until(s, b"READY-42", 3, log):
                    break
            s.sendall(b"stty -echo; mkdir -p /mnt/host && mount -t 9p -o trans=virtio,msize=1048576 host /mnt/host && udevadm settle && python3 /mnt/host/guest.py "
                      + what.encode() + b"; echo DONE-$((6*7))\n")
            seen = read_until(s, cut or b"DONE-42", 5400, log)
            if cut:
                time.sleep(4)
                vm.kill()
                vm.wait()
                return seen
        text = open(f"{run}/{boot_log}-shell.log", errors="replace").read()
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
ExecStart=/bin/bash -c 'echo; echo REPORT-BEGIN; cat /proc/cmdline; findmnt -rn -t btrfs,ext4,vfat -o TARGET,SOURCE,FSTYPE; lsblk -rn -o NAME,TYPE,FSTYPE,MOUNTPOINT; id asha; echo "root: $$(passwd -S root)"; cat /etc/hostname /etc/locale.conf /etc/vconsole.conf; readlink /etc/localtime; getent passwd liveuser || echo no-liveuser; pacman -Qq calamares 2>/dev/null || echo no-calamares; pacman -Q linux linux-headers linux-zen libreoffice-fresh foundry steam lutris nvidia-open-dkms nvidia-utils 2>/dev/null; dkms status; echo "$$(pacman -Qu | wc -l) packages have an update"; swapon --noheadings; systemctl is-enabled sddm NetworkManager; ls /home; cat /home/asha/keepme.txt 2>/dev/null; echo "failed units: $$(systemctl --failed --no-legend --plain | cut -d" " -f1 | tr "\\n" " ")"; echo REPORT-END'
"""


def credential(name, text):
    return ["-smbios", f"type=11,value=io.systemd.credential.binary:{name}={base64.b64encode(text.encode()).decode()}"]


def boot(windows=False, tag="boot", password=None, last=False):
    """Boots the installed disk alone. `windows` picks the menu's second
    entry, Windows, whose loader here is the UEFI shell; `last` picks the last, an
    entry guest.py added there."""
    extra = disk(f"{run}/disk.img", "TARGET1", BUS, 0)
    extra += credential("systemd.extra-unit.crucible-report.service", REPORT)
    extra += credential("systemd.unit-dropin.multi-user.target", "[Unit]\nWants=crucible-report.service\n")
    log = f"{run}/{tag}.log"
    # The firmware's variables as the install left them, to replay a first boot.
    if tag == "boot" and os.path.exists(f"{run}/vars.fd"):
        shutil.copy(f"{run}/vars.fd", f"{run}/vars-installed.fd")
    vm = qemu(extra, f"{run}/mon-{tag}.sock", log)
    q = Qmp(f"{run}/mon-{tag}.sock")
    wanted = "UEFI Interactive Shell" if windows else "REPORT-END"
    ok = False
    try:
        if windows or last:
            # End, over and over: whenever the menu appears it takes one, which
            # stops its countdown on the last entry. Windows is right after Forge OS.
            for _ in range(40):
                q.cmd("send-key", keys=[{"type": "qcode", "data": "end"}])
                time.sleep(0.4)
            if windows:
                for key in ("home", "down"):
                    q.cmd("send-key", keys=[{"type": "qcode", "data": key}])
                    time.sleep(0.4)
            q.shot(f"{W}/shots/{scenario}-{tag}-menu.png")
            q.cmd("send-key", keys=[{"type": "qcode", "data": "ret"}])
        start = time.time()
        typed = 0
        while time.time() - start < 600 and vm.poll() is None:
            time.sleep(3)
            if password and time.time() - start > 25 + typed * 45 and typed < 9:
                q.shot(f"{W}/shots/{scenario}-{tag}-unlock.png")
                q.type(password + "\n", LAYOUT)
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


def install():
    if scenario == "cut":
        if not session(live(), scenario, "cut", cut=b'"percent":40}'):
            return False
        print("HOST plug pulled at 40 percent", flush=True)
    return session(live(), sys.argv[1])


def secureboot():
    """Keys are enrolled and the loader signed from a first, ordinary boot; the
    setup is then tried in the second, with Secure Boot on."""
    for name in ("sbctl",):
        shutil.copy2(f"/usr/bin/{name}", f"{W}/share/{name}")
    shutil.copy(os.path.realpath("/usr/lib/libpcsclite.so.1"), f"{W}/share/libpcsclite.so.1")
    extra = live()
    return session(extra, "secureboot-enroll", "enroll") and session(extra, "secureboot", "secure")


def hold():
    """Keeps a VM with a screen up for vm/ctl.py until it is powered off."""
    if scenario == "ui":
        extra = live()
    else:
        # The second serial port is the root shell, as on the live stick.
        extra = disk(f"{run}/disk.img", "TARGET1", BUS, 0) + ["-serial", f"unix:{run}/shell.sock,server=on,wait=off"]
    extra += ["-device", "qemu-xhci", "-device", "usb-tablet"]
    print("HOLD up", flush=True)
    qemu(extra, f"{run}/mon.sock", f"{run}/{scenario}-boot.log").wait()


def share(path, name):
    """Puts a file in the share folder in one go: another VM may be reading it."""
    shutil.copy2(path, f"{W}/share/.{name}.{scenario}")
    os.replace(f"{W}/share/.{name}.{scenario}", f"{W}/share/{name}")


def main():
    os.makedirs(f"{W}/shots", exist_ok=True)
    os.makedirs(f"{W}/share", exist_ok=True)
    if scenario == "ui-disk":
        hold()
        return
    shutil.rmtree(run, ignore_errors=True)
    os.makedirs(run)
    for name in ("crucible-core", "crucible-run"):
        share(f"{TREE}/apps/crucible/build/cargo/release/{name}", name)
    share(f"{HERE}/guest.py", "guest.py")
    if not bios:
        shutil.copy(f"{Q}/share/edk2/x64/OVMF_VARS.4m.fd", f"{run}/vars.fd")
    git = lambda *a: subprocess.run(["git", "-C", TREE, *a], capture_output=True, text=True).stdout.strip()
    dirty = "+uncommitted" if git("status", "--porcelain", "apps/crucible") else ""
    sums = " ".join(f"{n}={hashlib.sha256(open(f'{W}/share/{n}', 'rb').read()).hexdigest()}" for n in ("crucible-core", "crucible-run"))
    for name in os.listdir(f"{W}/makepkg/pkg"):
        sums += f" package={hashlib.sha256(open(f'{W}/makepkg/pkg/{name}', 'rb').read()).hexdigest()}"
    print(f"BUILD {scenario} commit={git('rev-parse', '--short', 'HEAD')}{dirty} {sums}", flush=True)
    if scenario == "ui":
        for name in os.listdir(f"{W}/makepkg/pkg"):
            shutil.copy2(f"{W}/makepkg/pkg/{name}", f"{W}/share/{name}")
        hold()
        return
    if secure:
        ok = secureboot()
        print(f"RESULT {scenario}: setup refused and nothing written: {'PASS' if ok else 'FAIL'}")
    else:
        ok = install()
    if not secure:
        print(f"RESULT {scenario} install: {'PASS' if ok else 'FAIL'}")
    if ok and not secure:
        booted = boot(password=PASSWORD if encrypt else None)
        print(f"RESULT {scenario} boot: {'PASS' if booted else 'FAIL'}")
        if booted and scenario == "beside":
            booted = boot(windows=True, tag="windows")
            print(f"RESULT {scenario} start Windows from the menu: {'PASS' if booted else 'FAIL'}")
        if booted and LAYOUT != "us":
            booted = boot(tag="console", password=PASSWORD, last=True)
            print(f"RESULT {scenario} boot without the start-up screen (console keymap): {'PASS' if booted else 'FAIL'}")
        if booted and encrypt:
            key = open(f"{W}/share/out-{scenario}.key").read()
            booted = boot(tag="recovery", password=key)
            print(f"RESULT {scenario} boot with recovery key: {'PASS' if booted else 'FAIL'}")
    if "--keep" not in sys.argv:
        for f in ("disk.img", "other.img"):
            os.path.exists(f"{run}/{f}") and os.remove(f"{run}/{f}")


main()
