"""The terminal palette from the accent (docs/terminal-palette.md): forge-theme-sync's
and Forge Code's implementations against the shared vectors (Forge Terminal's C one
is checked by its own `meson test`), the contrast rules, and theme.sh."""
import importlib.machinery
import importlib.util
import json
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
SYNC = ROOT / "profile/airootfs/usr/local/bin/forge-theme-sync"
VECTORS = ROOT / "apps/forge-terminal/tests/palette-vectors.json"
NVIM_LUA = ROOT / "packages/forge-code/nvim/lua"


@pytest.fixture
def sync(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path))
    monkeypatch.setenv("PATH", "/nonexistent")
    loader = importlib.machinery.SourceFileLoader("forge_theme_sync", str(SYNC))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("forge_theme_sync", loader))
    loader.exec_module(module)
    return module


def vectors():
    return json.loads(VECTORS.read_text())


def test_python_matches_vectors(sync):
    assert sync.palette_vectors() == vectors()


def test_vectors_cover_three_accents_both_modes():
    cases = vectors()
    assert len({c["accent"] for c in cases}) >= 3
    assert {c["dark"] for c in cases} == {True, False}


@pytest.mark.parametrize("hue", range(0, 360, 20))
@pytest.mark.parametrize("dark", [True, False])
def test_contrast(sync, hue, dark):
    accent = "#{:02X}{:02X}{:02X}".format(*sync._hsl_bytes(hue, 70, 60))
    p = sync.terminal_palette(accent, dark)
    bg = sync.rgb(p["background"])
    assert sync.contrast(sync.rgb(p["foreground"]), bg) >= 7
    for i, c in enumerate(p["ansi"]):
        if i == (0 if dark else 15):
            continue
        assert sync.contrast(sync.rgb(c), bg) >= (3.0 if i == 8 else 4.5), (accent, dark, i, c)
    # Bright and normal never come out the same.
    assert all(p["ansi"][i] != p["ansi"][i + 8] for i in range(1, 7))


def test_accent_changes_the_feel(sync):
    """A different accent gives a different background and blue, but red, green and
    yellow keep their meaning."""
    a, b = sync.terminal_palette("#7F8EF5", True), sync.terminal_palette("#30A46C", True)
    assert a["background"] != b["background"] and a["ansi"][4] != b["ansi"][4]
    assert a["ansi"][1:4] == b["ansi"][1:4]


LUA = shutil.which("nvim") or shutil.which("luajit")


@pytest.mark.skipif(not LUA, reason="neither Neovim nor LuaJIT (Neovim's Lua) is installed")
def test_lua_matches_vectors(tmp_path):
    """Forge Code's palette.ansi(), run by Neovim (or plain LuaJIT, which is what
    Neovim runs), with plain Lua around it so either can run it."""
    cases = vectors()
    calls = ", ".join(f'{{"{c['accent']}", {str(c['dark']).lower()}}}' for c in cases)
    script = tmp_path / "vectors.lua"
    script.write_text(f"""
package.path = {json.dumps(str(NVIM_LUA) + "/?.lua")} .. ";" .. package.path
local palette = require("forge.palette")
for _, c in ipairs({{ {calls} }}) do
  local p = palette.ansi(c[1], c[2])
  io.stdout:write(p.background, " ", p.foreground, " ", table.concat(p.ansi, " "), "\\n")
end
""")
    cmd = [LUA, "--headless", "--clean", "-l", str(script)] if LUA.endswith("nvim") else [LUA, str(script)]
    run = subprocess.run(cmd, capture_output=True, text=True, timeout=60, check=True)
    got = [line.split() for line in run.stdout.splitlines() if line.strip()]
    want = [[c["background"], c["foreground"], *c["ansi"]] for c in cases]
    assert got == want


def test_shell_gets_the_terminal_colours(sync, tmp_path):
    sync.THEME.parent.mkdir(parents=True, exist_ok=True)
    sync.THEME.write_text(json.dumps({"dark": True, "accent": "#E5484D"}))
    sync.shell(sync.theme())
    text = sync.SHELL.read_text()
    p = sync.terminal_palette("#E5484D", True)
    assert f"FORGE_ANSI_4='{p['ansi'][4]}'" in text
    assert f"FORGE_ERROR='{p['ansi'][1]}'" in text
    assert f"FORGE_TERM_BG='{p['background']}'" in text

    # "classic" keeps the earlier prompt colours and writes no ANSI set.
    sync.THEME.write_text(json.dumps({"dark": True, "accent": "#E5484D", "terminalPalette": "classic"}))
    sync.shell(sync.theme())
    text = sync.SHELL.read_text()
    assert "FORGE_ANSI_" not in text and "FORGE_ERROR='#F28B9B'" in text


def test_fastfetch_colours(sync):
    sync.THEME.parent.mkdir(parents=True, exist_ok=True)
    sync.THEME.write_text(json.dumps({"dark": True, "accent": "#30A46C"}))
    assert sync.fastfetch(sync.theme()).startswith("accent")
    text = sync.FASTFETCH.read_text()
    body = json.loads("\n".join(line for line in text.splitlines() if not line.startswith("//")))
    p = sync.terminal_palette("#30A46C", True)
    assert body["accent"] == "#30A46C" and body["text"] == p["foreground"] and body["ansi"] == p["ansi"]
    assert sync.fastfetch(sync.theme()) == "already in step"
