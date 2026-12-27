"""Every Forge app and game has its own icon: each .desktop file in the repo
names one that branding-source/icons/generate.py draws, no two apps share
one, and one package owns each file."""
import re
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
ROOTS = ("apps", "packages", "games", "de/session")
SKIP = {"build", "pkg", "src", ".dart_tool", "target"}


def files(pattern):
    for root in ROOTS:
        for p in sorted((REPO / root).rglob(pattern)):
            if not SKIP & set(p.relative_to(REPO / root).parts[:-1]):
                yield p


def icons():
    """name -> the folders holding its scalable icon."""
    owners = {}
    for p in files("*.svg"):
        if p.parent.match("hicolor/scalable/apps"):
            owners.setdefault(p.stem, []).append(p.parents[3])
    return owners


def desktop_entries():
    """(app, Icon=) for every Forge desktop file, autostart entries counted
    as their app's."""
    out = []
    for pattern in ("*.desktop", "*.desktop.in"):
        for p in files(pattern):
            if p.name in ("hearth.desktop", "forgede.desktop"):  # the login session, not an app
                continue
            app = p.name.removesuffix(".in").removesuffix(".desktop").removesuffix("-autostart")
            out.append((app, re.search(r"(?m)^Icon=(.*)$", p.read_text())))
    install = (REPO / "de/tools/install.sh").read_text()
    for app, body in re.findall(r"applications/([\w.-]+)\.desktop\" <<(?:'?)DESK(?:'?)\n(.*?)\nDESK", install, re.S):
        out.append((app, re.search(r"(?m)^Icon=(.*)$", body)))
    return out


def test_every_desktop_file_has_its_own_icon():
    ours = icons()
    used = {}
    entries = desktop_entries()
    assert len({app for app, _ in entries}) == 27
    for app, icon in entries:
        assert icon, f"{app}: no Icon="
        name = icon[1]
        assert name in ours, f"{app}: Icon={name} is not one of Forge's"
        assert used.setdefault(name, app) == app, f"{app} and {used[name]} share {name}"
        assert name == app, f"{app}: its icon is named {name}"


def test_each_icon_has_one_owner_with_every_size():
    for name, owners in icons().items():
        assert len(owners) == 1, f"{name} is shipped by {owners}"
        for size in (16, 24, 32, 48, 64, 128, 256):
            assert (owners[0] / f"hicolor/{size}x{size}/apps/{name}.png").is_file(), (name, size)


def test_the_owner_installs_it():
    """The package (or Makefile) beside each icon folder copies it."""
    for name, (folder,) in icons().items():
        rel = folder.relative_to(REPO).as_posix()
        if rel.startswith("de/session"):
            assert "session/icons/hicolor" in (REPO / "de/tools/install.sh").read_text()
            continue
        package = folder.parent.parent if folder.parent.name == "data" else folder.parent
        build = [package / n for n in ("PKGBUILD", "Makefile", "CMakeLists.txt", "meson.build")]
        assert any(f.is_file() and "icons/hicolor" in f.read_text() for f in build), f"{name}: nothing installs {rel}"
        if rel.startswith("games/"):
            assert "${dir}/icons/hicolor" in (REPO / "packages/forge-games/PKGBUILD").read_text()
