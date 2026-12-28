"""What Forge OS 2.0 shares with an older ForgeDE installed beside it (read from
the sources; utils/install-forge-2.sh is what puts the two side by side)."""

import re
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
INSTALLER = (REPO / "utils/install-forge-2.sh").read_text()
UNITS = REPO / "de/session/systemd"


def bash_map(name):
    body = re.search(rf"declare -A {name}=\((.*?)\)\n", INSTALLER, re.S).group(1)
    return {k: v or w for k, v, w in re.findall(r'\[([\w-]+)\]=(?:"([^"]*)"|([\w-]+))', body)}


def test_installer_renames_every_old_app_id():
    """A pin left under an old id vanishes from the older desktop's dock."""
    legacy = (REPO / "de/crates/forge-ipc/src/legacy.rs").read_text()
    pairs = re.findall(r'^    \("(org\.forgeos\.\w+)", "(org\.forgeos\.\w+)"\),$', legacy, re.M)
    assert len(pairs) > 10
    names, ids = bash_map("old_names"), bash_map("old_ids")
    renamed = {
        f"org.forgeos.{i}": f"org.forgeos.{new}"
        for new, old in names.items()
        for i in ids.get(old, "").split()
    }
    for old, new in pairs:
        # Temper: the older desktop keeps its own settings and their entry.
        if new != "org.forgeos.temper":
            assert renamed.get(old) == new, old


def test_shared_units_stop_with_the_older_session():
    """Both sessions start these, so both targets must be able to stop them."""
    wanted = [u for u in UNITS.glob("forge-*.service") if "PartOf=" in u.read_text()]
    assert wanted
    for unit in wanted:
        text = unit.read_text()
        if "hearth-session.target" in text:
            assert re.search(r"^PartOf=.*\bforgede-session\.target\b", text, re.M), unit.name


def test_protocol_version_has_not_moved():
    """hearthctl and the portal also run beside the older desktop, speaking to
    its compositor: the protocol version must not have moved."""
    lib = (REPO / "de/crates/forge-ipc/src/lib.rs").read_text()
    assert re.search(r"PROTOCOL_VERSION: u32 = 1;", lib)
