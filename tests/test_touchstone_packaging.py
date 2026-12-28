"""Touchstone, the permission broker, as it is packaged: the paths it trusts are
where programs are installed, its unit does not take away what it needs, the
ISO's kernels can box apps, and an older ForgeDE's portals are not changed.
Nothing here needs a build, a session or root."""

import os
import re
import shutil
import signal
import stat
import subprocess
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[1]
DE = REPO / "de"
UNITS = DE / "session/systemd"


def read(path):
    return (REPO / path).read_text()


# ------------------------------------------------------------------ paths ---
def installed_programs():
    """Where the packages put programs, as their own build files say."""
    bins = re.search(r"^bins=\((.*)\)$", read("de/tools/install.sh"), re.M).group(1).split()
    found = {f"/usr/bin/{b}" for b in bins}
    for app in ("shell", "settings"):
        assert f'cp -r "$D/{app}/build/linux/x64/release/bundle" "$r/lib/hearth/{app}"' in read("de/tools/install.sh")
        name = re.search(r'set\(BINARY_NAME "([^"]+)"\)', read(f"de/{app}/linux/CMakeLists.txt")).group(1)
        found.add(f"/usr/lib/hearth/{app}/{name}")
    assert 'cp -r build/linux/x64/release/bundle/. "${pkgdir}/usr/lib/${pkgname}/"' in read("apps/smelter/PKGBUILD")
    name = re.search(r'set\(BINARY_NAME "([^"]+)"\)', read("apps/smelter/linux/CMakeLists.txt")).group(1)
    found.add(f"/usr/lib/smelter/{name}")
    return found


def trusted_paths():
    server = read("de/crates/touchstone/src/server.rs")
    roles = re.findall(r'\("(/usr/[^"]+)",\s*Role::\w+\)', server)
    assert len(roles) >= 5, "the broker's role list was not found"
    compositor = DE / "crates/hearth-comp/src/permissions.rs"
    if compositor.exists():
        roles += re.findall(r'const SHELL: &str = "([^"]+)"', compositor.read_text())
    return roles


def test_every_trusted_path_is_where_the_program_is_installed():
    # The broker knows a caller by /proc/PID/exe: a program that moves, or
    # becomes a script, is refused everything.
    missing = sorted(set(trusted_paths()) - installed_programs())
    assert not missing, f"trusted by path, but not installed there: {missing}"


def test_the_broker_is_started_from_where_it_is_installed():
    assert "/usr/bin/touchstone" in installed_programs()
    assert "ExecStart=/usr/bin/touchstone broker\n" in (UNITS / "touchstone.service").read_text()


# ------------------------------------------------------------------- unit ---
def test_only_the_hearth_session_wants_the_broker():
    unit = (UNITS / "touchstone.service").read_text()
    assert "[Install]" not in unit
    assert "PartOf=hearth-session.target\n" in unit
    wanted_by = [p.name for p in UNITS.glob("*") if p.is_file() and p.name != "touchstone.service"
                 and re.search(r"^(Wants|Requires)=.*\btouchstone\.service\b", p.read_text(), re.M)]
    assert wanted_by == ["hearth-session.target"]


def test_the_unit_keeps_what_the_broker_needs():
    lines = (UNITS / "touchstone.service").read_text().split("[Service]")[1].splitlines()
    keys = {l.split("=")[0] for l in lines if "=" in l and not l.startswith("#")}
    # A new directive must be checked against both tests below first.
    assert keys <= {"ExecStart", "Restart", "RestartSec", "UMask", "LimitCORE", "Slice"}


def test_why_no_private_user_namespace():
    # What ProtectSystem= and the like do to a user unit.
    out = subprocess.run(["unshare", "-U", "readlink", f"/proc/{os.getpid()}/exe"], capture_output=True, text=True)
    if "unshare failed" in out.stderr:
        pytest.skip("user namespaces are off here")
    assert out.returncode != 0 and not out.stdout


def test_why_no_new_privileges_is_not_set():
    helper = Path("/usr/bin/unix_chkpwd")
    if not helper.exists():
        pytest.skip("no unix_chkpwd")
    # It reads the password file through this bit, which NoNewPrivileges= ignores.
    assert helper.stat().st_mode & (stat.S_ISUID | stat.S_ISGID)


# ----------------------------------------------------------- dependencies ---
NEEDS = {"bubblewrap", "xdg-dbus-proxy", "xdg-desktop-portal"}


def test_dependencies_of_the_package_and_the_iso():
    depends = re.search(r"^depends=\((.*?)\)$", read("packages/hearth/PKGBUILD"), re.M | re.S).group(1)
    assert NEEDS | {"pipewire-pulse"} <= set(re.findall(r"'([^']+)'", depends))
    iso = set(read("profile/packages.x86_64").split("\n"))
    assert NEEDS | {"pipewire-pulse"} <= iso
    assert re.search(r"-p touchstone\b", read("packages/hearth/PKGBUILD"))


# --------------------------------------------------------------- Landlock ---
# Boxes need Landlock ABI 6 (kernel 6.12) to close abstract sockets.
KERNELS = {"linux", "linux-zen", "linux-lts", "linux-hardened"}


def iso_kernels():
    names = [l for l in read("profile/packages.x86_64").split("\n") if re.match(r"linux($|-)", l)]
    return [n for n in names if not re.match(r"linux-(atm$|firmware|api-)|.*-headers$", n)]


def test_iso_kernels_have_landlock_6():
    kernels = iso_kernels()
    assert kernels and set(kernels) <= KERNELS, f"a kernel nobody has checked: {kernels}"
    # A lsm= line on the boot command line replaces the kernel's own list.
    for d in ("grub", "syslinux", "efiboot"):
        for f in (REPO / "profile" / d).rglob("*"):
            if f.is_file():
                for lsm in re.findall(r"\blsm=(\S+)", f.read_text(errors="ignore")):
                    assert "landlock" in lsm.split(","), f"{f}: {lsm}"
    if not shutil.which("pacman"):
        pytest.skip("no pacman to ask for the kernels' versions")
    for k in kernels:
        info = subprocess.run(["pacman", "-Si", k], capture_output=True, text=True, env={"LC_ALL": "C"})
        assert info.returncode == 0, info.stderr
        major, minor = re.search(r"^Version\s*:\s*(\d+)\.(\d+)", info.stdout, re.M).groups()
        assert (int(major), int(minor)) >= (6, 12), f"{k} {major}.{minor}"


# ---------------------------------------------------------------- portals ---
def script(path, text):
    path.write_text("#!/bin/sh\n" + text + "\n")
    path.chmod(0o755)


@pytest.fixture
def helper(tmp_path):
    """The session helper installed in a folder, with a stand-in pgrep."""
    bin_, lib, stubs = tmp_path / "usr/bin", tmp_path / "usr/lib/hearth", tmp_path / "stubs"
    for d in (bin_, lib, stubs):
        d.mkdir(parents=True)
    shutil.copy(DE / "session/hearth-session", bin_ / "hearth-session")
    script(bin_ / "hearth-portal", "echo new")

    def run(*args, hearth, **env):
        script(stubs / "pgrep", "exit 0" if hearth else "exit 1")
        env = {"PATH": f"{stubs}:/usr/bin", **env}
        return subprocess.run([bin_ / "hearth-session", f"portal-{args[0]}", *args[1:]], env=env, capture_output=True, text=True,
                              check=True).stdout.strip()

    return run, bin_, lib


def test_the_older_desktop_keeps_its_own_backend(helper):
    run, bin_, _ = helper
    assert run("backend", hearth=False) == "new"  # no older desktop
    script(bin_ / "forge-portal", "echo old")
    assert run("backend", hearth=False) == "old"
    assert run("backend", hearth=True) == "new"
    (bin_ / "forge-portal").unlink()
    (bin_ / "forge-portal").symlink_to("hearth-portal")  # our own link
    assert run("backend", hearth=False) == "new"


def test_hearths_portal_setup_only_while_its_compositor_runs(helper, tmp_path):
    run, bin_, _ = helper
    f = tmp_path / "portal.env"
    run("env", str(f), hearth=True)
    assert f.read_text() == f"XDG_CONFIG_DIRS={bin_}/../lib/hearth/xdg:/etc/xdg\n"
    # Again, with what it set last time: not twice.
    run("env", str(f), hearth=True, XDG_CONFIG_DIRS=f"{bin_}/../lib/hearth/xdg:/a")
    assert f.read_text() == f"XDG_CONFIG_DIRS={bin_}/../lib/hearth/xdg:/a\n"
    run("env", str(f), hearth=False)
    assert not f.exists()


# What the older ForgeDE ships.
OLD_CONF = """[preferred]
default=gtk
org.freedesktop.impl.portal.Screenshot=forge
org.freedesktop.impl.portal.ScreenCast=wlr
org.freedesktop.impl.portal.Inhibit=none
"""


def chosen(tmp_path, config_dirs):
    """Which backends the real xdg-desktop-portal picks, on a bus of its own."""
    bus = tmp_path / "bus.conf"
    bus.write_text('<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen><policy context="default">'
                   '<allow send_destination="*"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>')
    env = {"PATH": "/usr/bin", "HOME": str(tmp_path), "XDG_RUNTIME_DIR": str(tmp_path / "run"),
           "XDG_CURRENT_DESKTOP": "Forge", "XDG_CONFIG_DIRS": config_dirs, "G_MESSAGES_DEBUG": "all",
           "XDG_DATA_DIRS": f"{tmp_path}/share:/usr/share"}
    log = tmp_path / "portal.log"
    with log.open("w") as f:
        portal = subprocess.Popen(["dbus-run-session", f"--config-file={bus}", "--", "/usr/lib/xdg-desktop-portal",
                                   "-v"], env=env, stdout=f, stderr=f, start_new_session=True)
        # It never exits by itself: read what it chose, then stop it. Slow
        # when the computer is busy.
        deadline = time.monotonic() + 60
        found = {}
        while len(found) < 3 and time.monotonic() < deadline and portal.poll() is None:
            time.sleep(0.2)
            found = {interface: backend for backend, interface in re.findall(
                r"Using (\w+)\.portal for org\.freedesktop\.impl\.portal\.(Access|Screenshot|ScreenCast) ",
                log.read_text(errors="replace"))}
        if portal.poll() is None:
            os.killpg(portal.pid, signal.SIGTERM)
        portal.wait(timeout=30)
    return found


@pytest.mark.skipif(not (os.access("/usr/lib/xdg-desktop-portal", os.X_OK) and shutil.which("dbus-run-session")),
                    reason="no xdg-desktop-portal or dbus-run-session")
def test_which_backends_the_portal_picks_in_each_session(tmp_path):
    portals = tmp_path / "share/xdg-desktop-portal/portals"
    portals.mkdir(parents=True)
    (tmp_path / "run").mkdir(mode=0o700)
    shutil.copy(DE / "session/portals/forge.portal", portals)
    for name, interfaces in (("gtk", "Access;org.freedesktop.impl.portal.FileChooser"),
                             ("wlr", "Screenshot;org.freedesktop.impl.portal.ScreenCast")):
        (portals / f"{name}.portal").write_text(
            f"[portal]\nDBusName=org.freedesktop.impl.portal.desktop.{name}\n"
            f"Interfaces=org.freedesktop.impl.portal.{interfaces};\n")
    (tmp_path / "share/xdg-desktop-portal/forge-portals.conf").write_text(OLD_CONF)
    hearth = tmp_path / "hearth/xdg-desktop-portal"
    hearth.mkdir(parents=True)
    shutil.copy(DE / "session/portals/forge-portals.conf", hearth)

    old = chosen(tmp_path, "/etc/xdg")
    assert (old.get("Screenshot"), old.get("ScreenCast"), old.get("Access")) == ("forge", "wlr", "gtk"), old
    new = chosen(tmp_path, f"{tmp_path}/hearth:/etc/xdg")
    assert (new.get("Screenshot"), new.get("ScreenCast"), new.get("Access")) == ("forge", "forge", "forge"), new
