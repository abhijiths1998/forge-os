#!/usr/bin/env python3
"""The Forge cast: fetch logos and wallpapers from the character SVGs.

The eight characters (*.svg here) are original flat-vector chibi art. Their
colours are CSS variables (--accent, --skin, --hair, --outfit); this sets
--accent (Forge's by default, or --accent) and renders them with rsvg-convert.

    python3 branding-source/cast/generate.py               logos + wallpapers
    python3 branding-source/cast/generate.py --logos-only  just the logos
    python3 branding-source/cast/generate.py --accent '#E5484D' --logos-dir DIR
    python3 branding-source/cast/generate.py --preview     one small wallpaper pair

Writes:
- de/crates/forge-fetch/data/logos/<name>.dark.png and .light.png: 256 px
  logos for forge-fetch, the character on a soft glass badge over a
  transparent background (installed to /usr/share/forge/logos/), and
  logos.json: each one's title and signature colour (for "match");
- out/cast-wallpaper-{light,dark}-WxH.png: 1080p, 1440p and 4K wallpapers
  with the cast on glass tiles (out/ isn't committed).

Needs rsvg-convert (librsvg), Pillow and numpy.
"""
import argparse
import json
import re
import subprocess
import sys
import tempfile
from io import BytesIO
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
OUT = HERE / "out"
LOGOS = ROOT / "de/crates/forge-fetch/data/logos"

# File stem → the logo's name (what `forge-fetch --logo NAME` takes).
CAST = [
    "shonen_fighter",
    "mecha_pilot",
    "wandering_ronin",
    "magical_girl",
    "cyberpunk_hacker",
    "yokai_guardian",
    "sky_pirate",
    "idol_singer",
]
FORGE_ACCENT = "#7F8EF5"

# Light/dark glass, as Forge Glass's surfaces.
LIGHT_BG = (238, 238, 248)
DARK_BG = (16, 18, 38)


def hex_rgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def recoloured(name, accent):
    """The SVG with --accent set and every var() written out (librsvg's CSS
    variable support varies between versions)."""
    text = (HERE / f"{name}.svg").read_text()
    values = dict(re.findall(r"--([\w-]+):\s*(#[0-9a-fA-F]{6})", text))
    values["accent"] = accent
    text = re.sub(r"(--accent:\s*)#[0-9a-fA-F]{6}", rf"\g<1>{accent}", text)
    return re.sub(r"var\(--([\w-]+)\)", lambda m: values[m.group(1)], text)


def render(name, accent, size):
    """The character as an RGBA image of size×size."""
    with tempfile.NamedTemporaryFile("w", suffix=".svg") as f:
        f.write(recoloured(name, accent))
        f.flush()
        png = subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size), f.name],
                             capture_output=True, check=True).stdout
    return Image.open(BytesIO(png)).convert("RGBA")


def rounded_mask(size, inset, radius, ss=4):
    m = Image.new("L", (size * ss, size * ss), 0)
    ImageDraw.Draw(m).rounded_rectangle(
        (inset * ss, inset * ss, (size - inset) * ss - 1, (size - inset) * ss - 1), radius=radius * ss, fill=255)
    return m.resize((size, size), Image.LANCZOS)


def badge(size, dark, accent):
    """A soft glass badge: a rounded square, tinted toward the accent, lit
    along its top edge, with a faint shadow, on transparency."""
    inset, radius = round(size * 0.04), round(size * 0.22)
    mask = rounded_mask(size, inset, radius)
    a = np.array(hex_rgb(accent), np.float32)
    base = np.array((27, 29, 43) if dark else (244, 245, 251), np.float32)
    top = base * 0.82 + a * 0.18
    bottom = base * 0.94 + a * 0.06
    t = np.linspace(0, 1, size, dtype=np.float32)[:, None, None]
    fill = (top * (1 - t) + bottom * t).repeat(size, axis=1)
    rgba = np.concatenate([fill, np.full((size, size, 1), 255 * (0.86 if dark else 0.9), np.float32)], axis=2)
    out = Image.fromarray(rgba.clip(0, 255).astype(np.uint8), "RGBA")
    out.putalpha(Image.fromarray((np.asarray(mask, np.float32) * (0.86 if dark else 0.9)).astype(np.uint8)))
    # The lit edge: a thin bright line inside the top of the badge.
    edge = Image.new("L", (size, size), 0)
    ImageDraw.Draw(edge).rounded_rectangle((inset + 1, inset + 1, size - inset - 2, size - inset - 2),
                                           radius=radius, outline=255, width=max(2, size // 128))
    fade = Image.linear_gradient("L").resize((size, size)).transpose(Image.FLIP_TOP_BOTTOM)
    edge = Image.fromarray((np.asarray(edge, np.float32) * (np.asarray(fade, np.float32) / 255) ** 2
                            * (0.55 if dark else 0.9)).astype(np.uint8))
    light = Image.new("RGBA", (size, size), (255, 255, 255, 0))
    light.putalpha(edge)
    out = Image.alpha_composite(out, light)
    # The shadow under it.
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow.putalpha(mask.filter(ImageFilter.GaussianBlur(size / 40)).point(lambda v: v * 0.35))
    shadow = shadow.transform(shadow.size, Image.AFFINE, (1, 0, 0, 0, 1, -size // 64))
    return Image.alpha_composite(shadow, out), mask


def logo(name, dark, accent, size=256):
    """The character on its badge, cut to the badge's shape."""
    plate, mask = badge(size, dark, accent)
    figure = render(name, accent, round(size * 0.92))
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    layer.alpha_composite(figure, ((size - figure.width) // 2, size - figure.height - round(size * 0.04)))
    clipped = np.asarray(layer).copy()
    clipped[..., 3] = (clipped[..., 3].astype(np.float32) * np.asarray(mask, np.float32) / 255).astype(np.uint8)
    return Image.alpha_composite(plate, Image.fromarray(clipped, "RGBA"))


def to_img(a):
    return Image.fromarray(np.clip(a * 255 + 0.5, 0, 255).astype(np.uint8))


def to_arr(im):
    return np.asarray(im, dtype=np.float32) / 255.0


def mesh_background(w, h, base, blobs):
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    xx /= w
    yy /= h
    img = np.empty((h, w, 3), np.float32)
    img[:] = np.array(base, np.float32) / 255
    for (cx, cy, rad, col, strength) in blobs:
        d2 = ((xx - cx) * (w / h)) ** 2 + (yy - cy) ** 2
        g = np.exp(-d2 / (2 * rad * rad))[..., None] * strength
        img = img * (1 - g) + (np.array(col, np.float32) / 255) * g
    return img


def wallpaper(w, h, dark, accent):
    """A soft mesh gradient with the cast on glass tiles, four by two."""
    base = DARK_BG if dark else LIGHT_BG
    blobs = [
        (0.15, 0.10, 0.45, (42, 52, 120), 0.85),
        (0.95, 0.15, 0.40, (78, 44, 92), 0.75),
        (0.55, 1.05, 0.35, (110, 56, 48), 0.55),
        (0.45, 0.45, 0.30, (36, 40, 88), 0.5),
    ] if dark else [
        (0.10, 0.08, 0.45, (190, 212, 246), 0.95),
        (0.95, 0.12, 0.40, (246, 205, 216), 0.85),
        (0.55, 1.05, 0.35, (250, 222, 196), 0.7),
        (0.45, 0.40, 0.30, (214, 205, 244), 0.6),
    ]
    canvas = to_img(mesh_background(w, h, base, blobs)).convert("RGBA")
    cols, rows = 4, 2
    tile = round(min(w / cols, h / rows) * 0.56)
    for i, name in enumerate(CAST):
        cx = round((i % cols + 0.5) * w / cols)
        cy = round((i // cols + 0.5) * h / rows)
        canvas.alpha_composite(logo(name, dark, accent, tile), (cx - tile // 2, cy - tile // 2))
    # Very light film grain so gradients don't band on 8-bit panels.
    rng = np.random.default_rng(7)
    rgb = to_arr(canvas.convert("RGB"))
    return to_img(rgb + rng.normal(0, 0.006, rgb.shape).astype(np.float32))


def logo_name(stem):
    return stem.replace("_", "-")


def signature_colour(stem):
    """The character's own colour (its hair), for forge-fetch's "match" mode:
    every logo carries the accent, so the accent can't tell them apart."""
    return re.search(r"--hair:\s*(#[0-9a-fA-F]{6})", (HERE / f"{stem}.svg").read_text()).group(1).upper()


def main(argv):
    ap = argparse.ArgumentParser(description="The Forge cast's fetch logos and wallpapers.")
    ap.add_argument("--accent", default=FORGE_ACCENT, help="the accent (#rrggbb); Forge's by default")
    ap.add_argument("--logos-dir", type=Path, default=LOGOS, help="where the fetch logos go")
    ap.add_argument("--logos-only", action="store_true")
    ap.add_argument("--preview", action="store_true", help="one 1280x720 wallpaper pair, no logos")
    args = ap.parse_args(argv)
    if not re.fullmatch(r"#[0-9a-fA-F]{6}", args.accent):
        ap.error("--accent takes #rrggbb")

    if not args.preview:
        args.logos_dir.mkdir(parents=True, exist_ok=True)
        for stem in CAST:
            for dark in (True, False):
                path = args.logos_dir / f"{logo_name(stem)}.{'dark' if dark else 'light'}.png"
                logo(stem, dark, args.accent).save(path, optimize=True)
                print("wrote", path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)
        index = args.logos_dir / "logos.json"
        known = json.loads(index.read_text()) if index.exists() else {}
        known.update({logo_name(s): {"colour": signature_colour(s), "title": s.replace("_", " ").title()} for s in CAST})
        index.write_text(json.dumps(known, indent=2, sort_keys=True) + "\n")
        print("wrote", index.name)
    if args.logos_only:
        return
    OUT.mkdir(parents=True, exist_ok=True)
    sizes = [(1280, 720)] if args.preview else [(1920, 1080), (2560, 1440), (3840, 2160)]
    for (w, h) in sizes:
        for dark in (False, True):
            name = f"cast-wallpaper-{'dark' if dark else 'light'}-{w}x{h}.png"
            wallpaper(w, h, dark, args.accent).save(OUT / name, optimize=True)
            print("wrote", name)


if __name__ == "__main__":
    main(sys.argv[1:])
