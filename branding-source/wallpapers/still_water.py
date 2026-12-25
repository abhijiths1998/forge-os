#!/usr/bin/env python3
"""Forge's painted wallpapers. This one paints Still Water: a lake between
hills, at dawn, day, dusk and night. A build-time tool: nothing at runtime
needs Python.

Needs numpy and OpenCV (headless). Without a system OpenCV:

    python3 -m venv de/target/wallvenv
    de/target/wallvenv/bin/pip install numpy opencv-python-headless
    de/target/wallvenv/bin/python branding-source/wallpapers/still_water.py

    still_water.py [--size 3840x2160] [--only dusk ...] [--out DIR]
                   [--png] [--check]

By default the pictures and metadata.json go into
de/session/wallpapers/ForgeStillWater (what tools/install.sh ships). --check
compares dusk and day, shrunk to 2560x1440, with the approved pictures in
de/docs/design/still-water.

The design was drawn at 2560x1440 (REF). Every size in pixels is given at
that size and scaled by s; random fields that depend on the size are drawn
at REF and resampled, so the hills, clouds and ripples are the same at any
resolution. The same seed gives the same picture.

A new scene is a new function like still_water() using the same helpers.
The other five (Backwater, Monsoon, Dunes, High Snow, Silk) are in scenes.py,
which builds on these helpers.
"""
import argparse
import json
from pathlib import Path

import cv2
import numpy as np

REPO = Path(__file__).resolve().parents[2]
DESIGN = REPO / "de/docs/design/still-water"
PACKAGE = REPO / "de/session/wallpapers/ForgeStillWater"
REF_W, REF_H = 2560, 1440
HORIZON = 0.60
SEED = 11


def rgb(colour):
    return np.array([int(colour[i:i + 2], 16) for i in (1, 3, 5)], np.float32) / 255


class Canvas:
    """A picture being painted: float RGB, with its pixel grid."""

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.s = h / REF_H  # what a design pixel is here
        self.hz = int(h * HORIZON)
        self.yy, self.xx = np.mgrid[0:h, 0:w].astype(np.float32)
        self.img = np.zeros((h, w, 3), np.float32)

    def mix(self, colour, alpha):
        """Paints `colour` over the picture by `alpha` (h x w)."""
        a = alpha[..., None]
        self.img = self.img * (1 - a) + colour * a


# --- helpers shared by every scene ------------------------------------------

def sky(c, stops):
    """A vertical gradient down to the horizon."""
    t = np.clip(c.yy[:, 0] / c.hz, 0, 1)
    st = np.stack([rgb(x) for x in stops])
    col = np.stack([np.interp(t, np.linspace(0, 1, len(st)), st[:, k]) for k in range(3)], 1)
    c.img = np.repeat(col[:, None, :], c.w, 1).astype(np.float32)


def distance(c, at):
    """Distance from `at` (fractions of the picture), in picture heights."""
    return np.hypot(c.xx - at[0] * c.w, c.yy - at[1] * c.h) / c.h


def glow(c, at, colour, strength, falloff=5.5):
    c.mix(rgb(colour), np.exp(-distance(c, at) * falloff) * strength)


def clouds(c, rng, colour, strength=0.38):
    """Soft long clouds in a band high up."""
    def field(rows, cols):
        coarse = rng.uniform(0, 1, (rows, cols)).astype(np.float32)
        return cv2.resize(coarse, (c.w, c.h), interpolation=cv2.INTER_CUBIC)

    noise = field(26, 9)
    noise += 0.5 * field(60, 16)
    band = np.exp(-((c.yy / c.h - 0.24) / 0.15) ** 2)
    c.mix(colour, np.clip((noise - 0.85) * 1.5, 0, 1) * band * strength)


def disc(c, at, colour, radius=0.043, soft=1.6):
    """The sun or the moon."""
    c.mix(rgb(colour), np.clip((radius - distance(c, at)) * c.h / (soft * c.s), 0, 1))


def stars(c, seed, colour, count):
    """A few faint ones, clear of the panel's strip."""
    rng = np.random.default_rng(seed)
    a = np.zeros((c.h, c.w), np.float32)
    for x, y, strength, size in rng.uniform(0, 1, (count, 4)):
        cx, cy = x * c.w, (0.07 + 0.25 * y) * c.h
        r = (0.9 + 0.8 * size) * c.s
        d = np.hypot(c.xx - cx, c.yy - cy)
        a = np.maximum(a, np.clip((r - d) / c.s + 0.5, 0, 1) * (0.18 + 0.30 * strength))
    c.mix(rgb(colour), a)


def ridge(rng, rough, x):
    """A hill line: octaves of waves, the finer ones random."""
    y = np.zeros_like(x)
    for o in range(9):
        f = 1.3 * 2 ** o
        if o > 4:
            y += np.interp(x * f, np.arange(int(f) + 4), rng.uniform(-1, 1, int(f) + 4)) * rough ** o
        else:
            y += np.sin(x * f * 2.1 + rng.uniform(0, 6.3)) * rough ** o
    return y


def hills(c, rng, far, near, mist, haze=0.75, low_mist=0.0, layers=7):
    """Ranges from far (pale) to near (dark), each with haze pooling at its
    foot, lower towards the middle so the water runs into the distance."""
    x = np.linspace(0, 1, c.w, dtype=np.float32)
    valley = (np.abs(x - 0.52) * 2) ** 1.6
    hz, h = c.hz, c.h
    for i in range(layers):
        k = i / (layers - 1)
        amp = h * (0.052 + 0.012 * i)
        top = hz - h * (0.185 - 0.022 * i) - ridge(rng, 0.46 + 0.02 * i, x + i * 3) * amp * 0.62 - valley * h * (0.03 + 0.026 * i)
        if i >= 4:
            top = hz - (hz - top) * (1.2 * np.tanh((valley * 1.7 + 0.08) / 1.2))
        a = np.clip(c.yy - top[None, :], 0, 1)[..., None]
        col = rgb(far) * (1 - k ** 0.8) + rgb(near) * k ** 0.8
        depth = np.clip((c.yy - top[None, :]) / (hz - top[None, :] + 1), 0, 1)
        m = ((depth ** 1.7) * (haze - 0.5 * k))[..., None]
        layer = col * (1 - m) + rgb(mist) * m
        c.img = c.img * (1 - a) + layer * a
        if low_mist and i < layers - 1:
            # A bank of mist lying in front of this range and behind the
            # next, so it has depth; thickest over the water's far end.
            at = c.hz - h * (0.105 * (1 - k) + 0.012)
            band = np.exp(-((c.yy - at) / (h * (0.042 - 0.022 * k))) ** 2)
            c.mix(rgb(mist), band * low_mist * (1 - 0.45 * k))


def ripple_field(c, rng, sigma_x, sigma_y):
    """Unit-variance smooth noise over the water, made at the design size."""
    rows = REF_H - int(REF_H * HORIZON)
    n = cv2.GaussianBlur(rng.normal(0, 1, (rows, REF_W)).astype(np.float32), (0, 0), sigmaX=sigma_x, sigmaY=sigma_y)
    n /= n.std()
    if (c.w, c.h - c.hz) != (REF_W, rows):
        n = cv2.resize(n, (c.w, c.h - c.hz), interpolation=cv2.INTER_CUBIC)
    return n


def water(c, rng, deep, glint, hot=None):
    """The reflection, its ripples lengthening towards us, over `deep`.
    `hot` = (strength, colour) warms the brightest reflected light."""
    hz, s = c.hz, c.s
    rows = c.h - hz
    wy = np.arange(rows, dtype=np.float32)
    dep = wy / rows
    near = ripple_field(c, rng, 60, 1.6)
    far = ripple_field(c, rng, 170, 6)
    rip = near * (1 - dep[:, None]) * 0.8 + far * dep[:, None] * 1.2
    sy = np.clip(hz - 2 * s - wy[:, None] * 1.28 - np.abs(rip) * (3 + 26 * dep[:, None]) * s, 0, c.h - 1).astype(np.float32)
    sx = (c.xx[hz:] + rip * (1 + 7 * dep[:, None]) * s).astype(np.float32)
    ref = cv2.remap(c.img.astype(np.float32), sx, sy, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)
    heat = np.clip((ref.mean(2) - 0.70) * 5, 0, 1)[..., None] * (hot[0] if hot else 0)
    if hot:
        ref = ref * (1 - heat) + np.array(hot[1], np.float32) * heat
    mix = (0.10 + 0.50 * dep ** 1.1)[:, None, None] * (1 - heat * 0.75)
    w = ref * (1 - mix) + rgb(deep) * mix
    w += np.clip(rip - 0.9, 0, 2)[..., None] * 0.028 * rgb(glint)
    c.img[hz:] = w


def waterline(c, colour, strength=0.35):
    c.mix(rgb(colour), np.exp(-((c.yy - c.hz) / (9 * c.s)) ** 2) * strength)


def finish(c, rng):
    """Vignette, then dither to 8 bits: no banding in the calm skies."""
    v = 1 - 0.16 * np.clip(np.hypot((c.xx / c.w - 0.5) * 1.2, c.yy / c.h - 0.5) - 0.35, 0, 1)[..., None]
    noise = rng.uniform(-0.8, 0.8, (c.h, c.w, 1))
    return np.clip(c.img * v * 255 + noise, 0, 255).astype(np.uint8)


# --- Still Water ------------------------------------------------------------

# Four times of day in one landscape. `light` is the sun or moon: where (as
# fractions), its colour and its glow.
STILL_WATER = {
    "dawn": dict(
        sky=["#4d6796", "#8994b8", "#ccabbd", "#f4c6ab", "#fde4b8"],
        far="#d3b1bb", near="#27395a", mist="#f4d9cd", light="#fff1d2", deep="#3a5078",
        at=(0.30, 0.392), glow=0.62, cloud=0.30, haze=0.80, low_mist=0.42,
        hot=(0.45, [1.0, 0.84, 0.70])),
    "day": dict(
        sky=["#6fa9d2", "#9cc6dd", "#c6dfe4", "#ecead9", "#fbeed6"],
        far="#b9d0d3", near="#2f6466", mist="#f1efe2", light="#fffdf2", deep="#3f8792",
        at=(0.36, 0.33), glow=0.42),
    "dusk": dict(
        sky=["#1d2b4f", "#4a5486", "#a5789a", "#f0a184", "#ffd3a1"],
        far="#dc9a92", near="#10192f", mist="#f3b295", light="#fff0cf", deep="#14213f",
        at=(0.69, 0.335), glow=0.55, hot=(0.7, [1.0, 0.74, 0.60])),
    "night": dict(
        sky=["#0b1128", "#121c3b", "#1c2a4e", "#2a3d66", "#40567f"],
        far="#32466d", near="#060a18", mist="#4a628c", light="#e6edfb", deep="#0b132c",
        at=(0.645, 0.285), glow=0.30, falloff=7.0, cloud=0.14, haze=0.66, radius=0.031,
        stars=22, hot=(0.55, [0.80, 0.86, 1.0])),
}


def still_water(time, w, h):
    p = STILL_WATER[time]
    rng = np.random.default_rng(SEED)
    c = Canvas(w, h)
    sky(c, p["sky"])
    glow(c, p["at"], p["light"], p["glow"], p.get("falloff", 5.5))
    clouds(c, rng, rgb(p["light"]) * 0.55 + rgb(p["mist"]) * 0.45, p.get("cloud", 0.38))
    if "stars" in p:
        stars(c, SEED + 1, p["light"], p["stars"])
    disc(c, p["at"], p["light"], p.get("radius", 0.043))
    hills(c, rng, p["far"], p["near"], p["mist"], p.get("haze", 0.75), p.get("low_mist", 0.0))
    water(c, rng, p["deep"], p["light"], p.get("hot"))
    waterline(c, p["mist"])
    return finish(c, rng)


# --- what ships -------------------------------------------------------------

# Each picture's own colours. "accent" has one for each mode (white or dark
# text reads on it), "dark" is the mode it asks for.
PICTURES = {
    "dawn": dict(dark=False, accent=dict(light="#9A4560", dark="#F0ACBD")),
    "day": dict(dark=False, accent=dict(light="#1F6D6B", dark="#8AD0C9")),
    "dusk": dict(dark=True, accent=dict(light="#9A4A2E", dark="#F4B08F")),
    "night": dict(dark=True, accent=dict(light="#3D5894", dark="#AAC1F0")),
}
METADATA = {
    "KPlugin": {
        "Authors": [{"Name": "forge-os"}],
        "Id": "ForgeStillWater",
        "License": "CC-BY-SA-4.0",
        "Name": "Still Water",
    },
    "X-Forge": {
        # Which picture each part of the day shows (wallpapers.toml's names).
        "times": {"morning": "dawn", "day": "day", "evening": "dusk", "night": "night"},
        # The Forge Glass hue: the design's glass keeps its own tint.
        "tintHue": 235,
        "pictures": PICTURES,
    },
}


def save(path, img):
    path.parent.mkdir(parents=True, exist_ok=True)
    params = []
    if path.suffix == ".jpg":
        # Full colour resolution and high quality, or the skies band.
        params = [cv2.IMWRITE_JPEG_QUALITY, 95, cv2.IMWRITE_JPEG_SAMPLING_FACTOR, cv2.IMWRITE_JPEG_SAMPLING_FACTOR_444,
                  cv2.IMWRITE_JPEG_OPTIMIZE, 1]
    if not cv2.imwrite(str(path), img[..., ::-1], params):
        raise SystemExit(f"couldn't write {path}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--size", default="3840x2160")
    ap.add_argument("--only", nargs="+", choices=list(STILL_WATER))
    ap.add_argument("--out", type=Path, help="write plain files here instead of the package")
    ap.add_argument("--png", action="store_true", help="lossless, to inspect")
    ap.add_argument("--check", action="store_true", help="compare with the approved pictures")
    args = ap.parse_args()
    w, h = map(int, args.size.split("x"))
    ext = "png" if args.png else "jpg"
    for time in args.only or STILL_WATER:
        img = still_water(time, w, h)
        folder = args.out or PACKAGE / "contents/times"
        save(folder / f"{time}.{ext}", img)
        print(folder / f"{time}.{ext}")
        if args.check and (DESIGN / f"{time}.png").exists():
            ref = cv2.imread(str(DESIGN / f"{time}.png"))[..., ::-1]
            small = cv2.resize(img, (ref.shape[1], ref.shape[0]), interpolation=cv2.INTER_AREA)
            diff = np.abs(small.astype(np.int16) - ref.astype(np.int16))
            print(f"  vs {time}.png: mean difference {diff.mean():.3f}/255, "
                  f"99th percentile {np.percentile(diff, 99):.0f}, max {diff.max()}")
        if not args.out and time == "dusk":
            save(PACKAGE / "contents/screenshot.png", cv2.resize(img, (640, 360), interpolation=cv2.INTER_AREA))
    if not args.out:
        (PACKAGE / "metadata.json").write_text(json.dumps(METADATA, indent=4) + "\n")


if __name__ == "__main__":
    main()
