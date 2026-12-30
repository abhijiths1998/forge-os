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
      Hearth's own two: Temper and the generic music tile
  de/crates/hearth-daemon/icons
      every app's and game's drawing with @FROM@/@TO@ for colours; hearth-daemon
      fills them from the accent (icons.rs) into the user's
      ~/.local/share/icons
  branding-source/icons/files
      folder, document and code file (wired into Ingot later)
"""

import math
import pathlib
import shutil
import subprocess
import sys

from glyphs import GLYPHS

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
TEMPLATES = ROOT / "de/crates/hearth-daemon/icons"
SIZES = (16, 24, 32, 48, 64, 128, 256)

# name, glyph, from, to (the pictures' nine first), where its package keeps it.
APPS = [
    ("org.forgeos.ingot", "folder", "#7fb4c4", "#4b7f99", "apps/ingot/data/icons"),
    ("org.forgeos.prospector", "compass", "#f0b18c", "#cf7a6b", "apps/prospector/data/icons"),
    ("org.forgeos.meniscus", "terminal", "#4a5370", "#232a42", "apps/meniscus/data/icons"),
    ("org.forgeos.smithy", "braces", "#8fa6dd", "#5168a8", "packages/smithy/icons"),
    ("org.forgeos.music", "music-2", "#d596ad", "#97608f", "de/session/icons"),
    ("org.forgeos.etch", "notebook-pen", "#f1d3a0", "#d19a5e", "apps/etch/data/icons"),
    ("org.forgeos.firebrand", "gamepad-2", "#a9a2dc", "#6c68ae", "apps/firebrand/data/icons"),
    ("org.forgeos.bloomery", "shopping-bag", "#9dc2a4", "#5b8f83", "apps/bloomery/data/icons"),
    ("org.forgeos.temper", "sliders-horizontal", "#b9c1cf", "#77839a", "de/session/icons"),
    ("org.forgeos.daymark", "calendar-days", "#e7a3a0", "#b4606e", "apps/daymark/data/icons"),
    ("org.forgeos.quench", "thermometer", "#e9968a", "#a84f5e", "apps/quench/data/icons"),
    ("org.forgeos.patina", "palette", "#c9a5db", "#8a62a6", "apps/patina/data/icons"),
    ("org.forgeos.wallpapers", "image", "#8cc8c0", "#3f8385", "apps/patina/data/icons"),
    ("org.forgeos.hallmark", "camera", "#9cc4e0", "#4d7dad", "apps/hallmark/data/icons"),
    ("org.forgeos.firstheat", "sparkles", "#f0c6a6", "#c28873", "apps/firstheat/data/icons"),
    ("org.forgeos.firesteel", "search", "#aab3d6", "#5c6493", "apps/firesteel/data/icons"),
    ("org.forgeos.cinder", "joystick", "#b9cf90", "#6e9155", "apps/cinder/data/icons"),
    ("org.forgeos.drophammer", "command", "#9b8ec3", "#584d85", "packages/drophammer/icons"),
    ("org.forgeos.tongs", "tongs", "#c3a1b8", "#7d5578", "apps/tongs/data/icons"),
    ("org.forgeos.mettle", "mettle", "#8fd0d8", "#3f6f9c", "apps/mettle/data/icons"),
    ("org.forgeos.bellows", "bellows", "#8fcfb4", "#3d8a72", "apps/bellows/data/icons"),
    ("org.forgeos.striker", "striker", "#f0bd66", "#c5683c", "apps/striker/data/icons"),
    ("org.forgeos.diecast", "diecast", "#8f93e6", "#4c4aa8", "apps/diecast/data/icons"),
    ("org.forgeos.weld", "weld", "#6f9fdb", "#33528f", "apps/weld/data/icons"),
    ("org.forgeos.smelter", "smelter", "#de8a6e", "#7f3847", "apps/smelter/data/icons"),
    ("org.forgeos.foundry", "foundry", "#97a4f8", "#5a68c6", "apps/foundry/data/icons"),
    ("org.forgeos.lattice", "lattice", "#5cc391", "#2a835b", "apps/foundry/data/icons"),
    ("org.forgeos.showpiece", "showpiece", "#f5a47e", "#c4603a", "apps/foundry/data/icons"),
    ("org.forgeos.typecast", "typecast", "#7ba6f5", "#3d6cc4", "apps/foundry/data/icons"),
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
        f"{GLYPHS.get(glyph + '-small', GLYPHS[glyph]) if small else GLYPHS[glyph]}</g></svg>\n"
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
            write(TEMPLATES / f"{name}.svg", tile(glyph, "@FROM@", "@TO@", game=game))
            write(TEMPLATES / f"{name}.small.svg", tile(glyph, "@FROM@", "@TO@", small=True, game=game))
    write(HERE / "files/folder.svg", folder("#f4b08f", "#ffd9bf"))
    write(HERE / "files/document.svg", document("file-text"))
    write(HERE / "files/code.svg", document("file-code"))
    write(TEMPLATES / "folder.svg", folder("@FOLDER@", "@EDGE@"))


if __name__ == "__main__":
    main()
