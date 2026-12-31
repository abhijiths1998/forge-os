#!/usr/bin/env python3
"""Runs as root inside the live system in a throwaway virtual machine (vm/drive.py
starts it): prepares the pretend disk, then installs with crucible-core and
crucible-run exactly as the screens would."""
import glob, hashlib, json, os, shutil, subprocess, sys, time

HOST = "/mnt/host"
busy = sys.argv[1].endswith("-busy")
scenario = sys.argv[1].removesuffix("-busy")
# (keyboard, password): the same pair is in drive.py.
LAYOUT, PASSWORD = {"enc-de": ("de", "Yz-zy:#/?@9"), "enc-fr": ("fr", "Yz-aq:#/?@9m")}.get(scenario, ("us", "Stillwater9x"))
assert "archisobasedir=forge" in open("/proc/cmdline").read(), "not the live VM"
# Not run from the share: a case started meanwhile puts its own there.
BIN = "/run/crucible-test"
os.makedirs(BIN)
for name in ("crucible-core", "crucible-run"):
    shutil.copy2(f"{HOST}/{name}", f"{BIN}/{name}")


def sh(*args, text=None, check=True):
    r = subprocess.run(args, input=text, capture_output=True, text=True)
    if check and r.returncode:
        sys.exit(f"FAIL {' '.join(args)}: {r.stderr}")
    return r.stdout


def settle():
    if subprocess.run(["udevadm", "settle", "--timeout=60"], capture_output=True).returncode:
        # Say what keeps the devices busy, and whether it ends.
        print(sh("ps", "-eo", "pid,ppid,stat,etimes,wchan:24,args", check=False), flush=True)
        print(sh("journalctl", "-b", "-u", "systemd-udevd", "-n", "40", "--no-pager", check=False), flush=True)
        say("devices still busy after 60 s:", sh("sh", "-c", "ps -eo stat,etimes,args | grep -E 'udev|^D' | grep -v grep | head -12", check=False).replace("\n", " ; "))
        sh("udevadm", "settle", "--timeout=600")
        say("devices quiet again")


def say(*a):
    print("GUEST", *a, flush=True)


def probe():
    return json.loads(sh(f"{BIN}/crucible-core", "probe"))


def target():
    """The disk under test is the one whose serial says so."""
    for d in probe()["disks"]:
        if d["id"]["serial"].startswith("TARGET"):
            return d
    sys.exit("FAIL no target disk")


def mounted(dev, fs, at, opts="rw"):
    os.makedirs(at, exist_ok=True)
    sh("mount", "-t", fs, "-o", opts, dev, at)
    return at


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while b := f.read(1 << 20):
            h.update(b)
    return h.hexdigest()


def part(dev, n):
    return f"{dev}p{n}" if dev[-1].isdigit() else f"{dev}{n}"


ESP, MSR, BASIC = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B", "E3C9E316-0B5C-4DB8-817D-F92DF00215AE", "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
LINUX = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
kept = {}


def make_windows(dev):
    sh("sfdisk", "-q", dev, text=f'label: gpt\nsize=100MiB, type={ESP}\nsize=16MiB, type={MSR}\nsize=100GiB, type={BASIC}\nsize=800MiB, type={BASIC}\n')
    settle()
    sh("mkfs.fat", "-F", "32", part(dev, 1))
    sh("mkfs.ntfs", "--fast", "-L", "Windows", part(dev, 3))
    sh("mkfs.ntfs", "--fast", "-L", "Recovery", part(dev, 4))
    settle()
    shell = next(p for p in ("/run/archiso/bootmnt/shellx64.efi", "/usr/share/edk2-shell/x64/Shell.efi") if os.path.exists(p))
    esp = mounted(part(dev, 1), "vfat", "/tmp/esp")
    for p in ("EFI/Microsoft/Boot/bootmgfw.efi", "EFI/BOOT/BOOTX64.EFI"):
        os.makedirs(os.path.dirname(f"{esp}/{p}"), exist_ok=True)
        sh("cp", shell, f"{esp}/{p}")
        kept[p] = sha(f"{esp}/{p}")
    sh("umount", esp)
    c = mounted(part(dev, 3), "ntfs3", "/tmp/c")
    os.makedirs(f"{c}/Windows/System32")
    os.makedirs(f"{c}/Users/asha/Documents")
    open(f"{c}/Windows/System32/ntoskrnl.exe", "wb").write(os.urandom(1 << 20))
    for i in range(8):
        p = f"Users/asha/Documents/file{i}.bin"
        # Far apart, so that shrinking has something to move.
        sh("fallocate", "-l", "9GiB", f"{c}/filler{i}")
        open(f"{c}/{p}", "wb").write(os.urandom(24 << 20))
        kept[p] = sha(f"{c}/{p}")
    for i in range(8):
        os.remove(f"{c}/filler{i}")
    sh("umount", c)


def make_own(dev):
    """Partitions as someone would have made them in GParted."""
    bios = not os.path.exists("/sys/firmware/efi")
    first = 'size=1MiB, type=21686148-6449-6E6F-744E-656564454649' if bios else f'size=1GiB, type={ESP}'
    sh("sfdisk", "-q", dev, text=f'label: gpt\n{first}\nsize=40GiB, type={LINUX}\nsize=5GiB, type={LINUX}\nsize=2GiB, type={LINUX}\n')
    settle()
    if not bios:
        sh("mkfs.fat", "-F", "32", part(dev, 1))
    for n, label in ((2, "oldroot"), (3, "oldhome"), (4, "data")):
        sh("mkfs.ext4", "-q", "-F", "-L", label, part(dev, n))
    for n, p in ((3, "asha/keepme.txt"), (4, "precious.txt")):
        at = mounted(part(dev, n), "ext4", "/tmp/m")
        os.makedirs(os.path.dirname(f"{at}/{p}"), exist_ok=True)
        open(f"{at}/{p}", "w").write(f"keep {n}\n")
        sh("umount", at)


GROUPS = {"online": ["office"], "enc-rtx": ["gaming"]}.get(scenario, [])


def pretend_card():
    """What forge-nvidia reads about the machine's devices. In /dev/shm, which
    the new system sees too while it is set up."""
    d = "/dev/shm/pretend/bus/pci/devices/0000:01:00.0"
    os.makedirs(d)
    for name, value in (("class", "0x030200"), ("vendor", "0x10de"), ("device", "0x25ad")):
        open(f"{d}/{name}", "w").write(value + "\n")
    os.environ["FORGE_SYSFS"] = "/dev/shm/pretend"


def automounter(dev):
    """Runs the desktop's automounter, and shows that it does open what appears
    on this very disk while setup isn't at work."""
    sh("systemctl", "start", "udisks2")
    sh("systemd-run", "--unit=automounter", "/usr/bin/udiskie", "--automount", "--no-notify", "--no-tray", "--no-file-manager")
    time.sleep(4)
    sh("sfdisk", "-q", dev, text=f"label: gpt\nsize=1GiB, type={BASIC}\n")
    settle()
    sh("mkfs.fat", "-F", "32", part(dev, 1))
    sh("udevadm", "trigger", "--action=change", part(dev, 1))
    for _ in range(20):
        time.sleep(1)
        if part(dev, 1) + " " in open("/proc/mounts").read():
            break
    else:
        sys.exit("FAIL the automounter opened nothing, so this proves nothing")
    say("check automounter-is-at-work ok")
    # As the desktop's Eject does it; after a plain umount it is opened again.
    sh("udisksctl", "unmount", "-b", part(dev, 1))
    time.sleep(5)
    assert part(dev, 1) + " " not in open("/proc/mounts").read(), "opened again after Eject"


def online():
    for _ in range(60):
        if sh("curl", "-sS", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "5", "https://archlinux.org", check=False).startswith("2"):
            return say("check internet ok")
        time.sleep(2)
    sys.exit("FAIL no internet in this VM")


def plan_for(disk, mode, encrypt, ntfs):
    choice = {
        "disk": disk["id"], "mode": mode, "encrypt": encrypt,
        "account": {"full_name": "Asha Rao", "username": "asha"}, "hostname": "forge-vm",
        "locale": "en_IN.UTF-8", "timezone": "Asia/Kolkata", "keyboard": {"layout": LAYOUT, "variant": ""},
        **({"groups": GROUPS} if GROUPS else {}),
    }
    r = subprocess.run([f"{BIN}/crucible-core", "plan"], input=json.dumps({"choice": choice, "ntfs": ntfs}), capture_output=True, text=True)
    return json.loads(r.stdout)


def inspect():
    return json.loads(sh(f"{BIN}/crucible-run", "inspect"))


def patient():
    """The machine this runs on is shared and slow at times; a disk that takes
    a minute must not be reset under the guest's feet."""
    for timeout in glob.glob("/sys/block/sd*/device/timeout"):
        open(timeout, "w").write("600")


def secure_boot_vm():
    """The two halves of the Secure Boot test (vm/drive.py secureboot)."""
    dev = target()["id"]["path"]
    if scenario == "secureboot-enroll":
        # A plan made while it was off, to hand to crucible-run once it is on.
        made = plan_for(target(), {"kind": "erase"}, False, [])
        open(f"{HOST}/out-secureboot.plan", "w").write(json.dumps(made["plan"]))
        env = f"LD_LIBRARY_PATH={HOST}"
        sh("env", env, f"{HOST}/sbctl", "create-keys")
        sh("env", env, f"{HOST}/sbctl", "enroll-keys", "--yes-this-might-brick-my-machine")
        loader = next(f"/dev/{os.path.basename(d)}" for d in glob.glob("/sys/block/vd*") if open(f"{d}/serial").read().strip() == "LOADER")
        at = mounted(loader, "vfat", "/tmp/ldr")
        sh("env", env, f"{HOST}/sbctl", "sign", f"{at}/EFI/BOOT/BOOTX64.EFI")
        sh("umount", at)
        say("check keys-enrolled-and-loader-signed ok")
    else:
        found = probe()
        assert found["secure_boot"] and "turn Secure Boot off" in found["secure_boot"], found["secure_boot"]
        say("check first-screen-says ok:", found["secure_boot"][:60])
        sh("dd", f"if={dev}", "bs=1M", "count=64", "status=none", "of=/tmp/before")
        before = sha("/tmp/before")
        refused = plan_for(target(), {"kind": "erase"}, False, [])
        assert "Secure Boot is on" in refused.get("error", ""), refused
        plan = open(f"{HOST}/out-secureboot.plan").read()
        r = subprocess.run([f"{BIN}/crucible-run", "install"], input=plan + "\n" + json.dumps({"password": PASSWORD}) + "\n", capture_output=True, text=True)
        last = json.loads(r.stdout.strip().splitlines()[-1])
        assert r.returncode and last["type"] == "failed" and "Secure Boot is on" in last["message"], last
        assert last["disk_state"] == "Nothing on any disk was changed.", last
        sh("dd", f"if={dev}", "bs=1M", "count=64", "status=none", "of=/tmp/after")
        assert sha("/tmp/after") == before, "the disk was written"
        say("check crucible-run-refuses ok:", last["message"][:60])
    say("ALL-OK")


def main():
    if scenario.startswith("secureboot"):
        patient()
        return secure_boot_vm()
    patient()
    disks = probe()["disks"]
    for d in disks:
        say("disk", d["id"]["path"], d["id"]["serial"], d["size_text"], "excluded:", d["excluded"])
    usb = [d for d in disks if d["usb"] and not d["id"]["serial"].startswith("TARGET")]
    assert usb and usb[0]["excluded"] == "boot_medium", "the stick must be excluded"
    say("check stick-excluded ok")
    dev = target()["id"]["path"]
    encrypt = scenario.startswith("enc")
    ntfs = []
    if scenario == "usb":
        automounter(dev)
    if GROUPS:
        online()
    if scenario == "enc-rtx":
        pretend_card()
    if scenario == "beside":
        make_windows(dev)
        # A hibernated Windows must be refused, and nothing touched.
        c = mounted(part(dev, 3), "ntfs3", "/tmp/c")
        open(f"{c}/hiberfil.sys", "wb").write(b"hibr" + bytes(8188))
        sh("umount", c)
        settle()
        r = plan_for(target(), {"kind": "beside", "forge_bytes": 60_000_000_000}, False, inspect())
        assert "hibernated" in r.get("error", ""), r
        say("check hibernated-refused ok:", r["error"])
        c = mounted(part(dev, 3), "ntfs3", "/tmp/c")
        os.remove(f"{c}/hiberfil.sys")
        sh("umount", c)
        settle()
        ntfs = inspect()
        say("ntfs", json.dumps(ntfs))
        mode = {"kind": "beside", "forge_bytes": 62_000_000_000}
    elif scenario == "own":
        make_own(dev)
        settle()
        esp = None if not os.path.exists("/sys/firmware/efi") else part(dev, 1)
        mode = {"kind": "own", "root": part(dev, 2), "esp": esp, "boot": None, "home": {"part": part(dev, 3), "format": False}}
    else:
        mode = {"kind": "erase"}
    settle()
    made = plan_for(target(), mode, encrypt, ntfs)
    if "error" in made:
        sys.exit(f"FAIL plan: {made['error']}")
    say("words", made["summary"]["loss"], "|", made["summary"]["loss_more"])
    if busy:
        sh("systemd-run", "--unit=busy", "sh", "-c", "while :; do udevadm trigger --action=change --subsystem-match=block; sleep 0.2; done")

    started = time.time()
    p = subprocess.Popen([f"{BIN}/crucible-run", "install"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    p.stdin.write(json.dumps(made["plan"]) + "\n" + json.dumps({"password": PASSWORD}) + "\n")
    p.stdin.close()
    last = None
    early_key = None
    for line in p.stdout:
        last = json.loads(line)
        if last["type"] == "key":
            early_key = last["recovery_key"]
        if last["type"] != "progress" or last["percent"] % 10 == 0:
            say("event", f"{last['type']} (with a recovery key)" if last.get("recovery_key") else line.strip())
    code = p.wait()
    if busy:
        sh("systemctl", "stop", "busy")
    say(f"install exit {code} after {int(time.time() - started)} s")
    log = open("/var/log/crucible.log").read()
    open(f"{HOST}/out-{scenario}.log", "w").write(log)
    if code or last["type"] != "done":
        sys.exit("FAIL install")
    if GROUPS:
        assert not last.get("note"), last
        say("check programs-added ok")
    if scenario == "usb":
        assert dev not in open("/proc/mounts").read(), "something opened the new system"
        assert sh("systemctl", "is-active", "automounter", check=False).strip() == "active", "the automounter had stopped"
        say("check automounter-kept-away ok")
    assert PASSWORD not in log, "password in the log"
    if last.get("recovery_key"):
        assert last["recovery_key"] not in log, "recovery key in the log"
        open(f"{HOST}/out-{scenario}.key", "w").write(last["recovery_key"])
    assert early_key == last.get("recovery_key") and bool(early_key) == encrypt, "the key was not told early"
    say("check no-secrets-in-log ok")
    assert os.stat("/var/log/crucible.log").st_mode & 0o777 == 0o600, "the log is open to others"
    assert sh(f"{BIN}/crucible-run", "log") == log, "crucible-run log differs"
    say("check log-is-root-only-and-readable-through-crucible-run ok")
    # In every mount namespace, not just this one.
    for table in glob.glob("/proc/[0-9]*/mountinfo"):
        try:
            mounts = open(table).read()
        except OSError:
            continue
        assert "/run/crucible/target" not in mounts, f"left mounted in {table}"
    assert not os.path.exists("/dev/mapper/cryptroot"), "left open"
    say("check nothing-left-open ok")

    settle()
    if scenario == "beside":
        c = mounted(part(dev, 3), "ntfs3", "/tmp/c", "ro,force")
        for p_, h in kept.items():
            if p_.startswith("Users"):
                assert sha(f"{c}/{p_}") == h, p_
        sh("umount", c)
        esp = mounted(part(dev, 1), "vfat", "/tmp/esp", "ro")
        for p_, h in kept.items():
            if p_.startswith("EFI"):
                assert sha(f"{esp}/{p_}") == h, p_
        sh("umount", esp)
        say("check windows-files-and-loader-unchanged ok")
    if scenario == "own":
        at = mounted(part(dev, 4), "ext4", "/tmp/m", "ro")
        assert open(f"{at}/precious.txt").read() == "keep 4\n"
        sh("umount", at)
        at = mounted(part(dev, 3), "ext4", "/tmp/m", "ro")
        assert open(f"{at}/asha/keepme.txt").read() == "keep 3\n"
        sh("umount", at)
        say("check kept-partitions ok")
        # The read-only mounts that play no journal back, on real file systems.
        for fs, opts in (("ext4", "ro,noload"), ("xfs", "ro,norecovery"), ("btrfs", "ro,rescue=nologreplay")):
            sh("truncate", "-s", "400M", f"/tmp/{fs}.img")
            sh(f"mkfs.{fs}", f"/tmp/{fs}.img")
            os.makedirs("/tmp/look", exist_ok=True)
            sh("mount", "-o", opts, f"/tmp/{fs}.img", "/tmp/look")
            sh("umount", "/tmp/look")
            os.remove(f"/tmp/{fs}.img")
        say("check look-only-mount-options ok")
    if LAYOUT != "us":
        boot = mounted(part(dev, 1), "vfat", "/tmp/boot")
        inside = sh("lsinitcpio", f"{boot}/initramfs-linux.img").split()
        say("initramfs holds", " ".join(n for n in inside if "keymap" in n or "vconsole" in n))
        # A second entry without the start-up screen, to try the console's keymap.
        cfg = open(f"{boot}/grub/grub.cfg").read()
        entry = cfg[cfg.index("menuentry "):]
        entry = entry[: entry.index("\n}") + 2]
        assert " splash" in entry, entry
        entry = entry.replace(" quiet", "").replace(" splash", " plymouth.enable=0").replace("menuentry '", "menuentry 'No start-up screen: ", 1).replace("$menuentry_id_option", "--id").replace("--id 'gnulinux-", "--id 'plain-")
        open(f"{boot}/grub/custom.cfg", "w").write(entry + "\n")
        sh("umount", boot)
    say("table", sh("lsblk", "-o", "NAME,SIZE,FSTYPE,PARTLABEL", dev).replace("\n", " ; "))
    say("ALL-OK")


try:
    main()
except SystemExit as e:
    say(e)
except Exception as e:
    say("FAIL", type(e).__name__, e)
say("END")
