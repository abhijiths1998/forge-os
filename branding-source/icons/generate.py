#!/usr/bin/env python3
"""Forge's app and game icons, in the Still Water style
(de/docs/design/still-water): a squircle (radius 29 %), a soft two-tone 160deg
gradient, a light top edge and a white rounded line glyph. The dock adds the
drop shadow, not the file.

    ./generate.py            write every icon (needs rsvg-convert for PNGs)

It writes, all committed (packages build from their own folder only). Each
icon has one owner, the package of its app, so no two packages ship a file:
  apps/*/data/icons, packages/*/icons, games/**/icons
      hicolor icons in fixed colours
  de/session/icons
      forgede's own two: ForgeDE Settings and the generic music tile
  de/crates/forge-daemon/icons
      the apps' drawings with @FROM@/@TO@ for colours; forge-daemon fills them
      from the accent (icons.rs) into the user's ~/.local/share/icons. Games
      are not there: they keep their colours.
  branding-source/icons/files
      folder, document and code file (wired into Forge Files later)
"""

import math
import pathlib
import shutil
import subprocess
import sys

from glyphs import GLYPHS

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
TEMPLATES = ROOT / "de/crates/forge-daemon/icons"
SIZES = (16, 24, 32, 48, 64, 128, 256)

# name, glyph, from, to (the pictures' nine first), where its package keeps it.
APPS = [
    ("org.forgeos.files", "folder", "#7fb4c4", "#4b7f99", "apps/forge-files/data/icons"),
    ("org.forgeos.browser", "compass", "#f0b18c", "#cf7a6b", "apps/forge-browser/data/icons"),
    ("org.forgeos.terminal", "terminal", "#4a5370", "#232a42", "apps/forge-terminal/data/icons"),
    ("org.forgeos.code", "braces", "#8fa6dd", "#5168a8", "packages/forge-code/icons"),
    ("org.forgeos.music", "music-2", "#d596ad", "#97608f", "de/session/icons"),
    ("org.forgeos.notes", "notebook-pen", "#f1d3a0", "#d19a5e", "apps/forge-notes/data/icons"),
    ("org.forgeos.gaming", "gamepad-2", "#a9a2dc", "#6c68ae", "apps/forge-gaming/data/icons"),
    ("org.forgeos.store", "shopping-bag", "#9dc2a4", "#5b8f83", "apps/forge-store/data/icons"),
    ("org.forgeos.desktopsettings", "sliders-horizontal", "#b9c1cf", "#77839a", "de/session/icons"),
    ("org.forgeos.calendar", "calendar-days", "#e7a3a0", "#b4606e", "apps/forge-calendar/data/icons"),
    ("org.forgeos.thermal", "thermometer", "#e9968a", "#a84f5e", "apps/forge-thermal/data/icons"),
    ("org.forgeos.themes", "palette", "#c9a5db", "#8a62a6", "apps/forge-themes/data/icons"),
    ("org.forgeos.wallpapers", "image", "#8cc8c0", "#3f8385", "apps/forge-themes/data/icons"),
    ("org.forgeos.shot", "camera", "#9cc4e0", "#4d7dad", "apps/forge-shot/data/icons"),
    ("org.forgeos.welcome", "sparkles", "#f0c6a6", "#c28873", "apps/forge-welcome/data/icons"),
    ("org.forgeos.launcher", "search", "#aab3d6", "#5c6493", "apps/forge-launcher/data/icons"),
    ("org.forgeos.arcade", "joystick", "#b9cf90", "#6e9155", "apps/forge-arcade/data/icons"),
    ("org.forgeos.emacs", "command", "#9b8ec3", "#584d85", "packages/forge-emacs/icons"),
]

GAMES = [
    ("bramble-bound", "fox", "#efae7c", "#bd6a52", "games/bramble-bound/icons"),
    ("hardlight", "sight", "#8d93b8", "#454a74", "games/hardlight/icons"),
    ("lumen-drift", "lumen", "#6f9aa8", "#2f4a63", "games/lumen-drift/icons"),
    ("orbit-golf", "orbit", "#a596d4", "#56498c", "games/orbit-golf/icons"),
    ("port-calder", "bridge", "#f0a98f", "#8f6a9c", "games/port-calder/icons"),
    ("prism-smash", "bricks", "#e29bc0", "#8c5296", "games/prism-smash/icons"),
    ("deep-delve", "delve", "#b3a08c", "#6b5750", "games/vintage/deep-delve/icons"),
    ("ember-isle", "beacon", "#82c0b4", "#3b7276", "games/vintage/ember-isle/icons"),
    ("nova-lancer", "lancer", "#7f9fd6", "#3c5294", "games/vintage/nova-lancer/icons"),
    ("relic-runner", "sunstone", "#e8c57e", "#ad7848", "games/vintage/relic-runner/icons"),
]


def gradient_ends(size=50.0, angle=160.0):
    """A CSS linear-gradient's line across a square, as SVG end points."""
    a = math.radians(angle)
    dx, dy = math.sin(a), -math.cos(a)
    half = (abs(size * dx) + abs(size * dy)) / 2
    c = size / 2
    return tuple(round(v, 3) for v in (c - dx * half, c - dy * half, c + dx * half, c + dy * half))


def tile(glyph, start, end, small=False, game=False):
    """One icon on a 50-unit tile. `small` (16 and 24 px) draws the glyph
    larger and heavier, so it stays a shape; a game's picture is larger."""
    size, stroke = (28, 1.8) if game else (25, 1.9)
    if small:
        size, stroke = 32, 2.3
    scale = size / 24
    at = (50 - size) / 2
    x1, y1, x2, y2 = gradient_ends()
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="50" height="50" viewBox="0 0 50 50">'
        f'<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}">'
        f'<stop offset="0" stop-color="{start}"/><stop offset="1" stop-color="{end}"/></linearGradient></defs>'
        '<rect width="50" height="50" rx="14.5" fill="url(#g)"/>'
        # The light top edge (CSS inset 0 1px 0 white 40 %).
        '<path d="M0 14.5A14.5 14.5 0 0 1 14.5 0H35.5A14.5 14.5 0 0 1 50 14.5'
        'A14.5 13.5 0 0 0 35.5 1H14.5A14.5 13.5 0 0 0 0 14.5Z" fill="#ffffff" fill-opacity="0.4"/>'
        f'<g transform="translate({round(at, 3)} {round(at, 3)}) scale({round(scale, 5)})" fill="none" '
        f'stroke="#ffffff" stroke-width="{stroke}" stroke-linecap="round" stroke-linejoin="round">'
        f"{GLYPHS[glyph]}</g></svg>\n"
    )


def folder(fill, edge):
    """The Files window's folder: the glyph filled, on its own canvas."""
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="84" height="84" viewBox="0 0 24 24">'
        f'<g fill="{fill}" stroke="{edge}" stroke-width="0.5" stroke-linecap="round" stroke-linejoin="round">'
        f"{GLYPHS['folder']}</g></svg>\n"
    )


def document(glyph, ink="#f3f1f6"):
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="56" height="56" viewBox="0 0 24 24">'
        f'<g fill="none" stroke="{ink}" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round">'
        f"{GLYPHS[glyph]}</g></svg>\n"
    )


def png(svg, out, size):
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size), "-o", str(out)], input=svg.encode(), check=True)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def main():
    if not shutil.which("rsvg-convert"):
        sys.exit("generate.py: rsvg-convert is not installed (librsvg)")
    for game, apps in ((False, APPS), (True, GAMES)):
        for name, glyph, start, end, where in apps:
            base = ROOT / where / "hicolor"
            write(base / "scalable/apps" / f"{name}.svg", tile(glyph, start, end, game=game))
            for size in SIZES:
                png(tile(glyph, start, end, small=size <= 24, game=game), base / f"{size}x{size}/apps" / f"{name}.png", size)
            if not game:
                write(TEMPLATES / f"{name}.svg", tile(glyph, "@FROM@", "@TO@"))
                write(TEMPLATES / f"{name}.small.svg", tile(glyph, "@FROM@", "@TO@", small=True))
    write(HERE / "files/folder.svg", folder("#f4b08f", "#ffd9bf"))
    write(HERE / "files/document.svg", document("file-text"))
    write(HERE / "files/code.svg", document("file-code"))
    write(TEMPLATES / "folder.svg", folder("@FOLDER@", "@EDGE@"))


if __name__ == "__main__":
    main()
