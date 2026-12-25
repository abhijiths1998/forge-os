#!/usr/bin/env python3
"""Five more painted scenes in Still Water's hand, each light and dark:
Backwater, Monsoon, Dunes, High Snow and Silk. Same venv as still_water.py.

    scenes.py [--only dunes ...] [--mode light dark] [--size 3840x2160]
              [--out DIR] [--png]

Writes packages Forge<Name> (the layout of ForgeStillWater) into --out,
by default de/target/step5c-wall/packages; with --flat, plain pictures instead.

Every scene is drawn in fractions of the picture, so it is the same at any
size; light and dark share the composition and differ only in palette.
"""
import argparse
import json

import cv2
import numpy as np

import still_water as sw
from still_water import REPO, SEED, Canvas, rgb

OUT = REPO / "de/target/step5c-wall/packages"


# --- drawing ----------------------------------------------------------------

def smooth(points, at):
    """A natural cubic spline through `points` [(x, y), ...], sampled at `at`.
    Beyond the ends it carries on straight."""
    p = np.array(points, np.float64)
    x, y = p[:, 0], p[:, 1]
    n = len(x)
    h = np.diff(x)
    a = np.zeros((n, n))
    b = np.zeros(n)
    a[0, 0] = a[-1, -1] = 1
    for i in range(1, n - 1):
        a[i, i - 1:i + 2] = h[i - 1], 2 * (h[i - 1] + h[i]), h[i]
        b[i] = 6 * ((y[i + 1] - y[i]) / h[i] - (y[i] - y[i - 1]) / h[i - 1])
    m = np.linalg.solve(a, b)
    q = np.clip(at, x[0], x[-1])
    i = np.clip(np.searchsorted(x, q, side="right") - 1, 0, n - 2)
    l, r = q - x[i], x[i + 1] - q
    v = (m[i] * r ** 3 + m[i + 1] * l ** 3) / (6 * h[i]) + (y[i] / h[i] - m[i] * h[i] / 6) * r + (y[i + 1] / h[i] - m[i + 1] * h[i] / 6) * l
    first = (y[1] - y[0]) / h[0] - h[0] * m[1] / 6
    last = (y[-1] - y[-2]) / h[-1] + h[-1] * m[-2] / 6
    v += np.where(at < x[0], (at - x[0]) * first, 0) + np.where(at > x[-1], (at - x[-1]) * last, 0)
    return v.astype(np.float32)


def line(c, points):
    """A spline given in fractions, as a height in pixels for every column."""
    return smooth(points, (np.arange(c.w) + 0.5) / c.w) * c.h


def under(c, top):
    """Coverage of everything below a height line, antialiased (by the line's
    own slope, so steep parts stay smooth)."""
    slope = np.sqrt(1 + np.gradient(top) ** 2)
    return np.clip((c.yy - top[None, :]) / slope[None, :] + 0.5, 0, 1).astype(np.float32)


def blend(a, b, t):
    """Between two colours ("#rrggbb" or arrays) by t (a number or h x w)."""
    a = rgb(a) if isinstance(a, str) else a
    b = rgb(b) if isinstance(b, str) else b
    t = np.asarray(t, np.float32)[..., None]
    return a * (1 - t) + b * t


def paint(c, colour, alpha):
    c.mix(rgb(colour) if isinstance(colour, str) else colour, np.asarray(alpha, np.float32))


def ease(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


def shapes(c, polys, ss=3):
    """Coverage of the union of polygons (pixel coordinates), supersampled."""
    big = np.zeros((c.h * ss, c.w * ss), np.uint8)
    for p in polys:
        cv2.fillPoly(big, [np.round((np.asarray(p, np.float64) * ss - 0.5) * 16).astype(np.int32)], 255, cv2.LINE_8, 4)
    return cv2.resize(big, (c.w, c.h), interpolation=cv2.INTER_AREA).astype(np.float32) / 255


def frac(c, points):
    return np.array(points, np.float64) * (c.w, c.h)


def bezier(p0, p1, p2, n=60):
    t = np.linspace(0, 1, n)[:, None]
    return (1 - t) ** 2 * p0 + 2 * (1 - t) * t * p1 + t ** 2 * p2


def tapered(path, widths):
    """A stroke along `path` whose width follows `widths`."""
    d = np.gradient(path, axis=0)
    d /= np.linalg.norm(d, axis=1)[:, None] + 1e-9
    nrm = np.stack([-d[:, 1], d[:, 0]], 1) * (np.asarray(widths)[:, None] / 2)
    return np.concatenate([path + nrm, (path - nrm)[::-1]])


def soft(c, a, sigma):
    """A blur by `sigma` design pixels, done small: it is all low frequency."""
    s = sigma * c.s
    f = max(1, int(s // 4))
    small = cv2.resize(a, (c.w // f, c.h // f), interpolation=cv2.INTER_AREA)
    small = cv2.GaussianBlur(small, (0, 0), sigmaX=s / f, sigmaY=s / f)
    return cv2.resize(small, (c.w, c.h), interpolation=cv2.INTER_LINEAR)


def sky(c, stops, bottom):
    """A vertical gradient from the top to `bottom` (a fraction)."""
    c.hz = int(c.h * bottom)
    sw.sky(c, stops)


def sun(c, p, radius=None):
    """The light: its glow and, if it has a size, its disc."""
    sw.glow(c, p["at"], p["light"], p["glow"], p.get("falloff", 4.5))
    r = p.get("radius", 0.043) if radius is None else radius
    if r:
        sw.disc(c, p["at"], p["light"], r)


def haze(c, at, half, colour, strength):
    """A level bank of mist."""
    paint(c, colour, np.exp(-((c.yy / c.h - at) / half) ** 2) * strength)


# --- Backwater --------------------------------------------------------------

def frond(crown, angle, length, sag, rng):
    """One coconut frond: a drooping rib with slender leaflets hanging off it.
    `angle` in degrees from level, upwards positive."""
    a = np.radians(angle)
    out = np.array([np.cos(a), -np.sin(a)])
    p1 = crown + out * length * 0.66 + (0, -length * 0.08)
    p2 = crown + out * length * 1.02 + (0, length * sag)
    rib = bezier(crown, p1, p2, 80)
    polys = [tapered(rib, np.linspace(length * 0.022, length * 0.002, len(rib)))]
    count = 27
    for i in range(count):
        t = 0.09 + 0.90 * i / (count - 1)
        k = t * (len(rib) - 1)
        j = min(int(k), len(rib) - 2)
        at = rib[j] + (rib[j + 1] - rib[j]) * (k - j)
        tan = rib[j + 1] - rib[j]
        tan /= np.linalg.norm(tan)
        size = length * 0.34 * np.sin(np.pi * (0.10 + 0.82 * t)) ** 0.8
        for side in (-1, 1):
            turn = np.radians(side * (56 - 30 * t))
            d = np.array([tan[0] * np.cos(turn) - tan[1] * np.sin(turn), tan[0] * np.sin(turn) + tan[1] * np.cos(turn)])
            ln = size * rng.uniform(0.92, 1.06)
            # Those on the upper side are foreshortened, or they stick up
            # over the rib like teeth.
            ln *= 1 - 0.62 * max(0.0, -d[1])
            mid = at + d * ln * 0.55 + (0, ln * 0.04)
            end = at + d * ln * 0.66 + (0, ln * 0.74)
            blade = bezier(at, mid, end, 16)
            w = length * 0.021 * np.sin(np.pi * np.linspace(0.20, 1.0, 16)) ** 0.9
            polys.append(tapered(blade, w))
    return polys


def palm(c, base, crown, bow, size, seed, fronds=None):
    """A coconut palm: trunk from `base` to `crown` (fractions) bowed sideways
    by `bow`, fronds `size` long (of the height)."""
    rng = np.random.default_rng(seed)
    b, t = frac(c, [base, crown])
    mid = (b + t) / 2 + (bow * c.w, 0)
    trunk = bezier(b, mid, t, 90)
    u = np.linspace(0, 1, 90)
    length = size * c.h
    width = length * (0.062 - 0.030 * u + 0.055 * np.exp(-u * 16))
    polys = [tapered(trunk, width)]
    fronds = fronds or [(172, 1.08, 0.40), (134, 0.90, 0.30), (108, 0.82, 0.52), (44, 0.90, 0.30), (4, 1.14, 0.46),
                        (-34, 0.66, 0.34), (214, 0.72, 0.38)]
    for angle, ln, sag in fronds:
        polys += frond(t, angle + rng.uniform(-5, 5), length * ln, sag, rng)
    for dx, dy in ((-0.045, 0.045), (0.025, 0.062), (0.062, 0.030), (-0.008, 0.028)):
        o = t + (dx * length, dy * length)
        ang = np.linspace(0, 2 * np.pi, 24)
        polys.append(o + np.stack([np.cos(ang), np.sin(ang)], 1) * length * 0.030)
    return polys


def grove(c, rng, base, points, radius, ss_polys):
    """A bank of rounded tree crowns sitting on the line `base`: `points`
    give the height of the bank above it (fractions)."""
    x = -0.02
    while x < 1.02:
        rise = float(smooth(points, np.array([x]))[0])
        r = radius * rng.uniform(0.45, 1.7) * min(1, max(rise, 0) / 0.035 + 0.05)
        if rise > 0.011:
            r = min(r, rise * 0.8 + 0.002)
            ang = np.linspace(0, 2 * np.pi, 40)
            o = np.array([x * c.w, (base - rise) * c.h + r * c.h * 0.7])
            ss_polys.append(o + np.stack([np.cos(ang) * r * 1.5, np.sin(ang) * r], 1) * c.h)
        x += radius * rng.uniform(0.35, 0.65)
    # The mass under the crowns.
    xs = np.linspace(-0.02, 1.02, 400)
    top = base - np.maximum(smooth(points, xs) - radius * 0.35, 0)
    on = smooth(points, xs) > 0.004
    for i in range(len(xs) - 1):
        if on[i] and on[i + 1]:
            ss_polys.append(frac(c, [(xs[i], top[i]), (xs[i + 1], top[i + 1]), (xs[i + 1], base + 0.002), (xs[i], base + 0.002)]))
    return ss_polys


def mirror(c, rng, deep, glint, calm=1.0, tint=(0.12, 0.52)):
    """Still water below the horizon: sw.water, with less of a ripple."""
    hz, s = c.hz, c.s
    rows = c.h - hz
    wy = np.arange(rows, dtype=np.float32)
    dep = wy / rows
    near = sw.ripple_field(c, rng, 70, 1.8)
    far = sw.ripple_field(c, rng, 190, 6)
    rip = near * (1 - dep[:, None]) * 0.8 + far * dep[:, None] * 1.1
    sy = np.clip(hz - 2 * s - wy[:, None] * 1.16 - np.abs(rip) * (1.5 + 9 * dep[:, None]) * s * calm, 0, c.h - 1)
    sx = c.xx[hz:] + rip * (0.6 + 1.6 * dep[:, None]) * s * calm
    ref = cv2.remap(c.img, sx.astype(np.float32), sy.astype(np.float32), cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)
    # A reflection is a little softer than the thing: fine detail doesn't crawl.
    ref = cv2.GaussianBlur(ref, (0, 0), sigmaX=2.6 * s, sigmaY=1.8 * s)
    mix = (tint[0] + (tint[1] - tint[0]) * dep ** 1.1)[:, None, None]
    w = ref * (1 - mix) + rgb(deep) * mix
    w += np.clip(rip - 1.1, 0, 1.6)[..., None] * 0.030 * rgb(glint)
    c.img[hz:] = w


def streak(c, x, y, length, thick, colour, strength):
    """A long thin level glint on water, pointed at both ends."""
    u = (c.xx / c.w - x) / (length / 2)
    v = (c.yy - y * c.h) / (thick * c.s)
    paint(c, colour, np.clip(1 - u * u, 0, 1) * np.clip(1 - np.abs(v) / np.sqrt(np.clip(1 - u * u, 0.05, 1)), 0, 1) * strength)


def vallam(c, x, y, size):
    """A country boat and its boatman, standing with the pole."""
    def at(points):
        return np.array([(x * c.w + px * size * c.h, y * c.h + py * size * c.h) for px, py in points])
    top = smooth([(-1.0, -0.20), (-0.75, -0.075), (-0.3, -0.045), (0.35, -0.045), (0.75, -0.08), (1.0, -0.22)], np.linspace(-1, 1, 60))
    keel = smooth([(-1.0, -0.20), (-0.7, 0.02), (-0.2, 0.065), (0.3, 0.065), (0.75, 0.02), (1.0, -0.22)], np.linspace(1, -1, 60))
    hull = list(zip(np.linspace(-1, 1, 60), top)) + list(zip(np.linspace(1, -1, 60), keel))
    man = [(0.50, -0.05), (0.54, -0.25), (0.53, -0.36), (0.57, -0.47), (0.63, -0.47), (0.66, -0.36), (0.63, -0.25),
           (0.66, -0.05), (0.62, -0.05), (0.595, -0.22), (0.565, -0.22), (0.54, -0.05)]
    ang = np.linspace(0, 2 * np.pi, 30)
    head = list(zip(0.60 + 0.045 * np.cos(ang), -0.525 + 0.05 * np.sin(ang)))
    pole = tapered(at([(0.43, -0.68), (0.90, 0.05)]), [size * c.h * 0.018] * 2)
    return [at(hull), at(man), at(head), pole]


BACKWATER = {
    "light": dict(
        sky=["#a9c9b4", "#c8dcc0", "#e6e8c6", "#f8edc9", "#fce3b4"],
        light="#fffbe8", at=(0.665, 0.415), glow=0.62, radius=0.040,
        far="#b4c9a3", mid="#809f78", near="#1f4232", bank="#234535", mist="#f3eccb", deep="#5f8c74",
        cloud="#fff6da", boat="#1f3d30", tint=(0.10, 0.62), sink=0.34),
    "dark": dict(
        sky=["#07161a", "#0d272a", "#1a3f3a", "#46664a", "#b59a58"],
        light="#ffe9ad", at=(0.665, 0.415), glow=0.46, radius=0.040,
        far="#4f6a4c", mid="#1f3d32", near="#040d0c", bank="#071512", mist="#a3a166", deep="#08201f",
        cloud="#a9bd8d", boat="#04100e", tint=(0.14, 0.72), sink=0.55),
}


def backwater(mode, w, h):
    p = BACKWATER[mode]
    rng = np.random.default_rng(SEED)
    c = Canvas(w, h)
    hz = 0.615
    sky(c, p["sky"], hz)
    sun(c, p)
    sw.clouds(c, rng, rgb(p["cloud"]), 0.24)
    # The far shore, then a nearer one that comes in from the right.
    far = shapes(c, grove(c, rng, hz, [(0, 0.075), (0.25, 0.045), (0.45, 0.026), (0.62, 0.030), (0.8, 0.062), (1, 0.085)], 0.014, []))
    paint(c, p["far"], far)
    haze(c, hz - 0.004, 0.028, p["mist"], 0.70)
    tops = []
    for k, (x, cy, size, bow) in enumerate([(0.215, 0.505, 0.050, 0.008), (0.252, 0.535, 0.038, -0.006),
                                            (0.775, 0.470, 0.060, -0.010), (0.822, 0.500, 0.052, 0.008)]):
        order = [(172, 1.0, 0.45), (128, 0.9, 0.3), (70, 0.72, 0.45), (30, 0.95, 0.35), (-18, 0.8, 0.4), (206, 0.6, 0.4)]
        tops += palm(c, (x - bow, hz), (x + bow * 0.4, cy), bow, size, 40 + k,
                     [(a + 17 * np.sin(k * 2.4 + i * 1.7), l * (1 + 0.2 * np.sin(k + i * 2.9)), g) for i, (a, l, g) in enumerate(order)])
    grove(c, rng, hz, [(0, 0.050), (0.14, 0.038), (0.27, 0.010), (0.36, -0.02), (0.64, -0.02), (0.74, 0.020), (0.86, 0.052), (1, 0.060)], 0.015, tops)
    mid = shapes(c, tops)
    paint(c, blend(p["mid"], p["mist"], np.clip((c.yy / c.h - (hz - 0.09)) / 0.09, 0, 1) ** 1.6 * 0.55), mid)
    # The near bank with the tall palms, leaning out over the water.
    near = palm(c, (0.102, 0.605), (0.176, 0.205), -0.018, 0.180, 3)
    near += palm(c, (0.078, 0.606), (0.050, 0.340), -0.012, 0.138, 9,
                 [(172, 0.95, 0.42), (130, 0.9, 0.36), (104, 0.78, 0.5), (48, 0.82, 0.34), (10, 0.95, 0.46), (-30, 0.6, 0.36), (212, 0.66, 0.34)])
    near += palm(c, (0.935, 0.606), (0.905, 0.385), 0.012, 0.112, 21)
    paint(c, p["near"], shapes(c, near))
    bank = grove(c, rng, hz, [(0, 0.075), (0.07, 0.062), (0.14, 0.030), (0.215, 0.004), (0.3, -0.03), (0.82, -0.03), (0.89, 0.010), (0.95, 0.034), (1, 0.044)], 0.017, [])
    paint(c, p["bank"], shapes(c, bank))
    mirror(c, rng, p["deep"], p["light"], tint=p["tint"])
    # The reflections sink into the water towards the dock.
    paint(c, p["deep"], ease((c.yy / c.h - 0.80) / 0.18) * p["sink"])
    sw.waterline(c, p["mist"], 0.26)
    for x, y, ln, a in [(0.665, 0.682, 0.16, 0.34), (0.652, 0.706, 0.09, 0.26), (0.684, 0.744, 0.12, 0.18),
                        (0.34, 0.690, 0.22, 0.16), (0.47, 0.775, 0.30, 0.10), (0.80, 0.812, 0.20, 0.09)]:
        streak(c, x, y, ln, 2.2, p["light"], a)
    boat = shapes(c, vallam(c, 0.585, 0.742, 0.085))
    flip = cv2.warpAffine(boat, np.float32([[1, 0, 0], [0, -1, 2 * 0.747 * c.h]]), (c.w, c.h))
    paint(c, p["boat"], flip * np.clip(1 - (c.yy / c.h - 0.747) / 0.07, 0, 1) * 0.42)
    paint(c, p["boat"], boat)
    streak(c, 0.585, 0.7478, 0.17, 1.8, p["light"], 0.40)
    return sw.finish(c, rng)


# --- Monsoon ----------------------------------------------------------------

def cloudbank(c, edge, lumps, softness):
    """A rain cloud seen from below: everything above a base line (spline
    points), with a few broad swells hanging under it."""
    x = (np.arange(c.w) + 0.5) / c.w
    low = line(c, edge)
    for cx, r, drop in lumps:
        u = (x - cx) / r
        low = low + (np.clip(1 - u * u, 0, 1) ** 2 * drop * c.h).astype(np.float32)
    d = c.yy - low[None, :]
    return np.clip(0.5 - d / (softness * c.s), 0, 1), np.maximum(-d, 0) / c.h


MONSOON = {
    "light": dict(
        sky=["#a7adc9", "#c3c7da", "#dcdde8", "#efecec", "#f4eee8"],
        cloud3="#c3c6da", cloud2="#adb1cc", cloud="#9297b8", cloud_lip="#f8f5f4", light="#fff4d6",
        far="#b4bad2", near="#323861", mist="#e9e7ee", rain="#ffffff", veil="#7c83aa",
        break_=1.0, ground="#2b3056"),
    "dark": dict(
        sky=["#121428", "#1b1e38", "#2b2f50", "#4b4b6c", "#8a7a84"],
        cloud3="#34375a", cloud2="#262946", cloud="#181a31", cloud_lip="#8d7f92", light="#ffdfae",
        far="#55587b", near="#090a17", mist="#7b7694", rain="#c9c7e6", veil="#23264a",
        break_=0.72, ground="#070812"),
}

# Where the cloud opens.
BREAK = (0.695, 0.365)


def monsoon(mode, w, h):
    p = MONSOON[mode]
    rng = np.random.default_rng(SEED)
    c = Canvas(w, h)
    sky(c, p["sky"], 0.66)
    nx, ny = c.xx / c.w, c.yy / c.h
    bx, by = BREAK
    gap = np.exp(-(((nx - bx) / 0.17) ** 2 + ((ny - by) / 0.11) ** 2))
    paint(c, p["light"], gap * p["break_"])
    near_break = np.exp(-(((nx - bx) / 0.20) ** 2))
    # Three decks, back to front, each lower edge a long calm line.
    for edge, lumps, softness, colour, lip in [
            ([(0, 0.420), (0.18, 0.405), (0.34, 0.425), (0.50, 0.385), (0.60, 0.325), (0.70, 0.300), (0.80, 0.350), (0.90, 0.405), (1, 0.395)],
             [(0.09, 0.15, 0.024), (0.30, 0.17, 0.032), (0.93, 0.13, 0.032)], 5, p["cloud3"], 0.85),
            ([(0, 0.305), (0.16, 0.325), (0.32, 0.285), (0.48, 0.300), (0.60, 0.235), (0.72, 0.205), (0.86, 0.275), (1, 0.300)],
             [(0.13, 0.19, 0.036), (0.42, 0.17, 0.030), (0.91, 0.16, 0.032)], 4, p["cloud2"], 0.40),
            ([(0, 0.165), (0.20, 0.135), (0.40, 0.150), (0.56, 0.095), (0.75, 0.085), (0.90, 0.135), (1, 0.125)],
             [(0.07, 0.17, 0.040), (0.34, 0.22, 0.036), (0.87, 0.18, 0.038)], 4, p["cloud"], 0.14),
    ]:
        a, up = cloudbank(c, edge, lumps, softness)
        # Darkest at the base, thinning into the deck above it.
        body = blend(colour, blend(colour, p["sky"][0], 0.55), ease(up / 0.17))
        paint(c, body, a)
        # The base catches the light near the break, and a little everywhere.
        paint(c, p["cloud_lip"], a * np.exp(-up / 0.016) * (lip * (0.10 + 0.90 * near_break)))
    fall = ease((ny - 0.31) / 0.08) * ease((0.66 - ny) / 0.24)
    # Shafts from the break, against the sky.
    u = nx + (ny - by) * 0.20
    for x0, half, a in [(0.645, 0.018, 0.30), (0.702, 0.030, 0.22), (0.758, 0.010, 0.24)]:
        paint(c, p["light"], np.exp(-((u - x0 - (ny - by) * (x0 - bx) * 0.8) / (half * (1 + (ny - by) * 2.4))) ** 4) * fall * a * p["break_"])

    ranges = [
        ([(0, 0.565), (0.08, 0.525), (0.17, 0.450), (0.215, 0.442), (0.27, 0.485), (0.36, 0.530), (0.45, 0.570), (0.56, 0.610),
          (0.68, 0.585), (0.76, 0.530), (0.815, 0.512), (0.90, 0.552), (1, 0.535)], 0.0),
        ([(0, 0.610), (0.10, 0.590), (0.22, 0.630), (0.36, 0.680), (0.50, 0.675), (0.63, 0.630), (0.73, 0.570), (0.825, 0.498),
          (0.868, 0.492), (0.93, 0.535), (1, 0.515)], 0.25),
        ([(0, 0.478), (0.055, 0.490), (0.125, 0.560), (0.19, 0.580), (0.28, 0.650), (0.40, 0.720), (0.54, 0.748), (0.70, 0.730),
          (0.85, 0.700), (1, 0.700)], 0.52),
        ([(0, 0.800), (0.20, 0.805), (0.38, 0.790), (0.52, 0.760), (0.64, 0.712), (0.73, 0.660), (0.81, 0.668), (0.90, 0.622), (1, 0.580)], 0.76),
        ([(0, 0.770), (0.10, 0.800), (0.23, 0.860), (0.42, 0.900), (0.64, 0.885), (0.82, 0.848), (0.92, 0.860), (1, 0.852)], 1.0),
    ]
    x = np.linspace(0, 1, c.w, dtype=np.float32)
    for i, (pts, k) in enumerate(ranges):
        # A little of Still Water's unevenness, so no line is a pure curve.
        top = line(c, pts) - ridge_(rng, x + i * 3) * c.h * 0.0065
        a = under(c, top)
        if i >= 2:
            a = np.maximum(a, fringe(c, rng, top, 0.0042 + 0.0022 * k))
        col = blend(p["far"], p["near"], k ** 0.9)
        depth = np.clip((c.yy - top[None, :]) / (0.17 * c.h), 0, 1)
        col = blend(col, p["mist"], ease(depth) * (0.82 - 0.45 * k))
        if i == len(ranges) - 1:
            col = blend(p["near"], p["ground"], ease((c.yy - top[None, :]) / (0.14 * c.h)))
        paint(c, col, a)
        if i == 0:
            _rain(c, p, rng, nx, ny, [(0.335, 0.052, 0.62), (0.418, 0.022, 0.40)], 0.425, 0.70)
        if i == 1:
            # Sun through the break lands on this range.
            paint(c, p["light"], a * np.exp(-((nx - 0.60) / 0.10) ** 2) * np.exp(-depth * 2.0) * 0.34 * p["break_"])
            _rain(c, p, rng, nx, ny, [(0.925, 0.044, 0.66), (0.858, 0.017, 0.40)], 0.405, 0.76)
        if i < len(ranges) - 1:
            haze(c, [0.625, 0.690, 0.760, 0.835][i], 0.026, p["mist"], [0.45, 0.34, 0.26, 0.15][i])
    return sw.finish(c, rng)


def fringe(c, rng, top, size):
    """The rounded crowns of a forest along a hill's line."""
    ang = np.linspace(0, 2 * np.pi, 20)
    # Stands and clearings: crowns grow where this is high.
    stand = rng.uniform(0, 1, 40)
    polys, x = [], 0.0
    while x < c.w:
        thick = float(np.interp(x / c.w * 39, np.arange(40), stand)) ** 1.5
        r = size * c.h * rng.uniform(0.6, 1.3) * (0.25 + 1.9 * thick)
        y = top[min(int(x), c.w - 1)] + r * 0.62
        # Crowns a little taller than wide.
        polys.append(np.stack([x + np.cos(ang) * r, y + np.sin(ang) * r * 1.25], 1))
        x += r * rng.uniform(0.6, 1.2)
    return shapes(c, polys, 2)


def ridge_(rng, x):
    return sw.ridge(rng, 0.52, x)


def _rain(c, p, rng, nx, ny, veils, head, foot):
    """A curtain of far rain hanging from a cloud: soft slanted bands, with a
    few long hair-fine threads in them."""
    slant = 0.20
    u = nx + (ny - head) * slant
    fall = ease((ny - head + 0.01) / 0.11) * ease((foot - ny) / 0.22)
    threads = np.zeros((c.h, c.w), np.float32)
    for x0, half, a in veils:
        # A crisper leading edge than trailing one, so it reads as a curtain.
        d = u - x0
        shape = np.exp(-(d / np.where(d < 0, half * 0.6, half * 1.25)) ** 2)
        shape *= 1 + 0.12 * np.sin(d / half * 6.0 + x0 * 30) + 0.07 * np.sin(d / half * 15.0)
        paint(c, p["veil"], shape * fall * a)
        for _ in range(int(half * 700)):
            uu = x0 + rng.normal(0, half * 0.6)
            y0 = rng.uniform(head, foot - 0.10)
            ln = rng.uniform(0.06, 0.14)
            ends = frac(c, [(uu - (y0 - head) * slant, y0), (uu - (y0 + ln - head) * slant, y0 + ln)])
            # Drawn in pieces, so that it fades in and out along its length.
            strength = rng.uniform(0.4, 1.0)
            joints = np.round((ends[0] + np.linspace(0, 1, 13)[:, None] * (ends[1] - ends[0])) * 16).astype(int).tolist()
            for j in range(12):
                cv2.line(threads, joints[j], joints[j + 1], float(strength * np.sin(np.pi * (j + 0.5) / 12)),
                         max(1, round(1.0 * c.s)), cv2.LINE_AA, 4)
    threads = cv2.GaussianBlur(threads, (0, 0), 0.7 * c.s)
    paint(c, p["rain"], threads * fall * 0.36)


# --- Dunes ------------------------------------------------------------------

DUNES = {
    "light": dict(
        sky=["#9fc0c4", "#cdd9cc", "#efe4c6", "#f8dcae", "#f6cd9a"],
        light="#fffaea", at=(0.205, 0.365), glow=0.55, radius=0.036,
        haze="#f6d6a8", far_lit="#e9b983", far_shade="#cf9272",
        lit="#f0b25c", lit_low="#cf8440", shade="#9a4d33", shade_low="#6e3327", rim="#ffe9b8"),
    "dark": dict(
        sky=["#100d24", "#1d1635", "#342446", "#5e3950", "#a4645a"],
        light="#ffe6bd", at=(0.205, 0.365), glow=0.34, radius=0.030,
        haze="#8a5458", far_lit="#72454f", far_shade="#432b42",
        lit="#8e5340", lit_low="#4d2b33", shade="#251527", shade_low="#140c1b", rim="#f0b479",
        stars=18),
}


def dune(c, p, top_points, ridges, k, sink=0.62):
    """One dune: `top_points` is its outline against what is behind, `ridges`
    are crests running down towards us from it, as (x, y) points by rising y
    with the lee side's edge (x, y) points: the face between them is in shade.
    k is how near it is (0 far, 1 near)."""
    top = line(c, top_points)
    a = under(c, top)
    d = c.yy - top[None, :]
    lit = blend(p["far_lit"], p["lit"], ease(k * 1.25))
    lit_low = blend(p["far_lit"], p["lit_low"], ease(k * 1.25))
    shade = blend(p["far_shade"], p["shade"], ease(k * 1.2))
    shade_low = blend(p["far_shade"], p["shade_low"], ease(k * 1.2))
    col = blend(lit, lit_low, ease(d / (0.26 * c.h)))
    # Haze pools at the foot of the far ones.
    foot = ease(d / (0.20 * c.h)) * max(0.0, 1 - k * 1.3) * sink
    col = blend(col, p["haze"], foot)
    paint(c, col, a)
    rows = (np.arange(c.h) + 0.5) / c.h
    for crest, edge in ridges:
        cx = smooth([(y, x) for x, y in crest], rows) * c.w
        ex = smooth([(y, x) for x, y in edge], rows) * c.w
        start = crest[0][1] * c.h
        side = 1 if edge[-1][0] > crest[-1][0] else -1
        inside = np.clip((c.xx - cx[:, None]) * side + 0.5, 0, 1) * np.clip((ex[:, None] - c.xx) * side + 0.5, 0, 1)
        inside *= np.clip(c.yy - start + 2, 0, 1) * a
        dy = np.clip((c.yy - start) / (c.h - start), 0, 1)
        fc = blend(shade, shade_low, ease(dy * 1.5))
        # Light bounced off the sand opens the shade away from the crest.
        away = np.clip((c.xx - cx[:, None]) * side / (0.30 * c.w), 0, 1)
        fc = blend(fc, lit_low, ease(away) * 0.30)
        fc = blend(fc, p["haze"], ease(dy * 2.2) * max(0.0, 1 - k * 1.3) * sink)
        paint(c, fc, inside)
        # The sand is brightest right at the crest, and its edge catches.
        dist = (cx[:, None] - c.xx) * side
        on = np.where(dist >= 0, 1.0, 0.0) * np.clip(c.yy - start, 0, 1) * a * np.clip(1 - dy * 1.3, 0, 1)
        paint(c, p["rim"], np.exp(-dist / (0.035 * c.w), where=dist >= 0, out=np.zeros_like(dist)) * on * 0.22 * (0.4 + 0.6 * k))
        paint(c, p["rim"], np.exp(-((dist - 1.5 * c.s) / (1.8 * c.s)) ** 2) * np.clip(c.yy - start, 0, 1) * a * np.clip(1 - dy * 1.6, 0, 1) * 0.55)


def dunes(mode, w, h):
    p = DUNES[mode]
    rng = np.random.default_rng(SEED)
    c = Canvas(w, h)
    sky(c, p["sky"], 0.62)
    if "stars" in p:
        sw.stars(c, SEED + 1, p["light"], p["stars"])
    sun(c, p)
    # A long far erg, two ranks of it.
    dune(c, p, [(0, 0.565), (0.11, 0.530), (0.19, 0.548), (0.33, 0.500), (0.44, 0.555), (0.58, 0.540), (0.70, 0.575), (0.86, 0.545), (1, 0.565)],
         [([(0.33, 0.500), (0.352, 0.53), (0.33, 0.57), (0.36, 0.64)], [(0.36, 0.50), (0.43, 0.546), (0.50, 0.585), (0.57, 0.64)]),
          ([(0.11, 0.530), (0.128, 0.55), (0.11, 0.60), (0.13, 0.66)], [(0.14, 0.53), (0.20, 0.56), (0.21, 0.59), (0.17, 0.66)])], 0.0)
    haze(c, 0.60, 0.035, p["haze"], 0.55)
    dune(c, p, [(0, 0.610), (0.14, 0.640), (0.30, 0.612), (0.46, 0.628), (0.60, 0.585), (0.73, 0.505), (0.82, 0.560), (1, 0.590)],
         [([(0.73, 0.505), (0.754, 0.545), (0.715, 0.60), (0.700, 0.65), (0.73, 0.75)], [(0.755, 0.50), (0.83, 0.562), (0.915, 0.605), (0.985, 0.66), (1.08, 0.75)])], 0.30)
    haze(c, 0.665, 0.040, p["haze"], 0.36)
    # The great dune on the left and its neighbour.
    dune(c, p, [(0, 0.640), (0.10, 0.575), (0.215, 0.470), (0.31, 0.570), (0.44, 0.670), (0.62, 0.715), (0.80, 0.690), (1, 0.720)],
         [([(0.215, 0.470), (0.252, 0.525), (0.247, 0.575), (0.200, 0.655), (0.195, 0.735), (0.290, 0.860), (0.305, 1.02)],
           [(0.228, 0.47), (0.315, 0.535), (0.390, 0.610), (0.485, 0.695), (0.550, 0.770), (0.565, 0.850), (0.545, 0.930), (0.530, 1.02)])], 0.70)
    haze(c, 0.79, 0.050, p["haze"], 0.14)
    dune(c, p, [(0, 0.920), (0.20, 0.945), (0.38, 0.905), (0.55, 0.840), (0.74, 0.735), (0.805, 0.705), (0.88, 0.755), (1, 0.795)],
         [([(0.805, 0.705), (0.788, 0.745), (0.720, 0.800), (0.650, 0.850), (0.645, 0.905), (0.69, 1.02)],
           [(0.815, 0.705), (0.872, 0.762), (0.945, 0.815), (1.040, 0.850), (1.140, 0.910), (1.20, 1.02)])], 1.0)
    return sw.finish(c, rng)


# --- High Snow --------------------------------------------------------------

SNOW = {
    "light": dict(
        sky=["#5f8fc4", "#8fb4da", "#bcd4e8", "#dfe7ee", "#f3e9e4"],
        light="#fffaf0", at=(0.155, 0.335), glow=0.50, radius=0.034,
        snow="#fdf8f3", snow_low="#e4eaf4", shadow="#7f9cc8", shadow_low="#9db5d8",
        far_snow="#e6ecf4", far_shadow="#b3c6e0", mist="#e3ebf4",
        ridge="#456592", ridge2="#22395e", ground="#1a2b4a"),
    "dark": dict(
        sky=["#050b1d", "#0a1532", "#13244a", "#223a66", "#3c5784"],
        light="#e9f2ff", at=(0.155, 0.335), glow=0.34, radius=0.028,
        snow="#a9c3e6", snow_low="#6685b4", shadow="#253c6a", shadow_low="#2c4572",
        far_snow="#5d7aa8", far_shadow="#2f4874", mist="#4a6591",
        ridge="#152747", ridge2="#09132a", ground="#050b1a", stars=30),
}


def peak(c, p, left, spine, right, base, far, gullies=(), ribs=()):
    """A snow mountain in facets. `left` runs from the foot up to the summit,
    `right` from the summit down; `spine` from the summit down to the base is
    where light turns to shade. All in fractions."""
    summit = left[-1]
    body = shapes(c, [frac(c, left + right[1:] + [(right[-1][0], base), (left[0][0], base)])])
    lee = shapes(c, [frac(c, spine + [(right[-1][0], base)] + right[::-1][:-1])])
    lit = p["far_snow"] if far else p["snow"]
    low = p["far_snow"] if far else p["snow_low"]
    shade = p["far_shadow"] if far else p["shadow"]
    shade_low = p["far_shadow"] if far else p["shadow_low"]
    t = ease((c.yy / c.h - summit[1]) / (base - summit[1]))
    paint(c, blend(lit, low, t), body)
    paint(c, blend(shade, shade_low, t), np.minimum(lee, body))
    for g in gullies:  # shade cut into the lit face
        paint(c, blend(shade, shade_low, t), np.minimum(shapes(c, [frac(c, g)]), body) * (0.55 if far else 0.85))
    for r in ribs:  # light standing out of the shaded face
        paint(c, blend(lit, low, t), np.minimum(shapes(c, [frac(c, r)]), body) * 0.45)
    # Valley haze swallows the foot.
    paint(c, p["mist"], body * ease((c.yy / c.h - (base - 0.22)) / 0.20) * (0.96 if far else 0.90))


def high_snow(mode, w, h):
    p = SNOW[mode]
    rng = np.random.default_rng(SEED)
    c = Canvas(w, h)
    sky(c, p["sky"], 0.70)
    if "stars" in p:
        sw.stars(c, SEED + 1, p["light"], p["stars"])
    sun(c, p)
    sw.clouds(c, rng, rgb(p["light"]) * 0.6 + rgb(p["mist"]) * 0.4, 0.16)
    # The far chain.
    peak(c, p, [(-0.02, 0.60), (0.07, 0.515), (0.105, 0.525), (0.175, 0.450)], [(0.175, 0.450), (0.168, 0.52), (0.19, 0.58), (0.17, 0.72)],
         [(0.175, 0.450), (0.235, 0.515), (0.265, 0.510), (0.37, 0.615)], 0.72, True)
    peak(c, p, [(0.26, 0.64), (0.33, 0.555), (0.36, 0.565), (0.430, 0.490)], [(0.430, 0.490), (0.440, 0.555), (0.418, 0.61), (0.445, 0.72)],
         [(0.430, 0.490), (0.475, 0.545), (0.505, 0.540), (0.60, 0.645)], 0.72, True)
    peak(c, p, [(0.80, 0.63), (0.87, 0.520), (0.897, 0.530), (0.945, 0.445)], [(0.945, 0.445), (0.935, 0.53), (0.962, 0.59), (0.945, 0.72)],
         [(0.945, 0.445), (0.985, 0.500), (1.08, 0.57)], 0.72, True)
    # The mountain, off to the right of the clock.
    peak(c, p,
         [(0.40, 0.77), (0.505, 0.625), (0.545, 0.605), (0.590, 0.505), (0.627, 0.480), (0.668, 0.385), (0.695, 0.295)],
         [(0.695, 0.295), (0.691, 0.365), (0.705, 0.430), (0.702, 0.500), (0.724, 0.570), (0.722, 0.660), (0.748, 0.82)],
         [(0.695, 0.295), (0.718, 0.345), (0.734, 0.350), (0.775, 0.455), (0.812, 0.480), (0.858, 0.575), (0.892, 0.585), (0.99, 0.77)],
         0.78, False,
         gullies=[[(0.668, 0.385), (0.672, 0.455), (0.655, 0.530), (0.622, 0.640), (0.638, 0.545), (0.650, 0.470)],
                  [(0.590, 0.505), (0.598, 0.560), (0.578, 0.625), (0.535, 0.720), (0.566, 0.600), (0.574, 0.545)]],
         ribs=[[(0.734, 0.350), (0.747, 0.425), (0.760, 0.490), (0.792, 0.585), (0.752, 0.510), (0.737, 0.430)],
               [(0.812, 0.480), (0.822, 0.540), (0.862, 0.635), (0.822, 0.580), (0.806, 0.525)]])
    peak(c, p,
         [(-0.08, 0.76), (0.03, 0.655), (0.06, 0.660), (0.145, 0.555), (0.172, 0.560), (0.255, 0.495)],
         [(0.255, 0.495), (0.250, 0.56), (0.278, 0.615), (0.252, 0.70), (0.275, 0.80)],
         [(0.255, 0.495), (0.30, 0.560), (0.325, 0.558), (0.385, 0.645), (0.42, 0.66), (0.50, 0.77)],
         0.80, False,
         gullies=[[(0.172, 0.560), (0.180, 0.615), (0.160, 0.675), (0.115, 0.750), (0.142, 0.665), (0.150, 0.600)]])
    # Rock and forest ridges, big quiet shapes.
    paint(c, p["mist"], ease((c.yy / c.h - 0.66) / 0.10) * 0.85)
    for k, (pts, colour, depth, fog, woods) in enumerate([
            ([(0, 0.705), (0.12, 0.755), (0.24, 0.800), (0.38, 0.775), (0.52, 0.805), (0.66, 0.775), (0.79, 0.735), (0.90, 0.745), (1, 0.700)], p["ridge"], 0.16, 0.55,
             [(0.035, 0.085, 0.032), (0.93, 0.075, 0.034)]),
            ([(0, 0.790), (0.14, 0.825), (0.30, 0.875), (0.48, 0.900), (0.64, 0.865), (0.80, 0.850), (1, 0.800)], p["ridge2"], 0.16, 0.30,
             [(0.015, 0.11, 0.058), (0.19, 0.035, 0.036), (0.875, 0.06, 0.040), (0.985, 0.08, 0.060)])]):
        top = line(c, pts) - ridge_(rng, np.linspace(0, 1, c.w, dtype=np.float32) + k * 3) * c.h * 0.006
        d = c.yy - top[None, :]
        col = blend(colour, p["mist"], ease(d / (depth * c.h)) * fog)
        col = blend(col, p["ground"], ease((c.yy / c.h - 0.88) / 0.11))
        paint(c, col, np.maximum(under(c, top), firs(c, rng, top, woods)))
    return sw.finish(c, rng)


def firs(c, rng, top, woods):
    """Stands of firs on a ridge line: (middle, half width, tallest)."""
    polys = []
    for mid, half, tall in woods:
        x = mid - half
        while x < mid + half:
            u = (x - mid) / half
            ht = tall * c.h * (1 - 0.55 * u * u) * rng.uniform(0.55, 1.05)
            px = x * c.w
            foot = top[int(np.clip(px, 0, c.w - 1))] + 0.012 * c.h
            half_w = ht * 0.23
            side = []
            for j in range(1, 6):
                t = j / 5
                side += [(half_w * t, -ht + ht * t), (half_w * t * 0.55, -ht + ht * t + ht * 0.012)]
            side = side[:-1]
            pts = [(0, -ht)] + side + [(-dx, dy) for dx, dy in side[::-1]]
            polys.append([(px + dx, foot + dy) for dx, dy in pts])
            x += ht * 0.30 / c.w * rng.uniform(0.7, 1.5)
    return shapes(c, polys)


# --- Silk -------------------------------------------------------------------

SILK = {
    "light": dict(
        sky=["#ece2f6", "#f4e6f3", "#fbe9ee", "#fdeee6", "#fdf0e2"],
        light="#fffaf2", at=(0.60, 0.24), glow=0.75, falloff=3.0,
        folds=[("#fae3ee", "#e8c2e8", "#cdaee6"), ("#f9d0e4", "#dba0de", "#b68cda"),
               ("#f4b9da", "#c47fd0", "#9a6fca"), ("#eb9fd2", "#a45cbe", "#7851b4"),
               ("#d883c8", "#8540a8", "#573a96")],
        warm="#ffe3c8", rim="#fff8f6", shade="#6a3d8f", shadow=0.26),
    "dark": dict(
        sky=["#0c0719", "#140b26", "#211035", "#351845", "#4a2150"],
        light="#f7b6e6", at=(0.60, 0.24), glow=0.19, falloff=2.6,
        folds=[("#54286a", "#2e1a4c", "#1d1438"), ("#6e2e7a", "#341a52", "#1b1134"),
               ("#8c3688", "#3b1854", "#180e30"), ("#a5428f", "#401650", "#130b29"),
               ("#b84f95", "#40134a", "#0d0820")],
        warm="#ff9f9a", rim="#ffd0ec", shade="#05020d", shadow=0.55),
}

# Each fold's crest, back to front, in a frame turned by SLANT: u runs up to
# the right along the folds, v across them, in picture heights from the
# middle. Then how far its light reaches.
SLANT = -23
FOLDS = [
    ([(-1.15, 0.12), (-0.68, 0.22), (-0.22, 0.02), (0.24, 0.08), (0.66, -0.08), (1.15, 0.05)], 0.24),
    ([(-1.15, 0.46), (-0.70, 0.16), (-0.20, 0.20), (0.26, 0.34), (0.70, 0.10), (1.15, 0.02)], 0.22),
    ([(-1.15, 0.20), (-0.72, 0.40), (-0.27, 0.52), (0.18, 0.27), (0.62, 0.22), (1.15, 0.40)], 0.22),
    ([(-1.15, 0.66), (-0.62, 0.52), (-0.12, 0.44), (0.34, 0.56), (0.78, 0.42), (1.15, 0.27)], 0.20),
    ([(-1.15, 0.62), (-0.55, 0.76), (0.00, 0.70), (0.50, 0.58), (1.15, 0.66)], 0.20),
]


def silk(mode, w, h):
    p = SILK[mode]
    rng = np.random.default_rng(SEED)
    c = Canvas(w, h)
    sky(c, p["sky"], 1.0)
    sun(c, p, 0)
    cos, sin = np.cos(np.radians(SLANT)), np.sin(np.radians(SLANT))
    X, Y = (c.xx - c.w / 2) / c.h, (c.yy - c.h / 2) / c.h
    u, v = X * cos + Y * sin, -X * sin + Y * cos
    for i, ((pts, reach), (hi, mid, low)) in enumerate(zip(FOLDS, p["folds"])):
        crest = smooth(pts, u)
        slope = np.sqrt(1 + ((smooth(pts, u + 0.002) - crest) / 0.002) ** 2)
        d = (v - crest) / slope
        # Light runs along each fold in one long swell, a little further on
        # in each, so no two catch it at the same place.
        beam = np.exp(-((u - 0.55 + 0.27 * i) / 0.52) ** 2)
        # Its shadow on what is behind, just above the crest.
        paint(c, p["shade"], np.where(d < 0, np.exp(np.minimum(d, 0) / 0.045), 0) * p["shadow"] * 0.75)
        t = np.clip(d / reach, 0, 2.5)
        col = blend(hi, mid, ease(t))
        col = blend(col, low, ease((t - 0.45) / 1.1))
        col = blend(col, mid, (1 - beam) * (1 - ease(t)) * 0.7)
        col = blend(col, p["warm"], beam * np.exp(-t * 1.6) * 0.55)
        # A second, gentler swell inside the fold.
        swell = np.exp(-((t - 1.30 - 0.30 * np.sin(u * 2.6 + i * 2.0)) / 0.34) ** 2)
        col = blend(col, hi, swell * 0.26 * (0.3 + 0.7 * beam))
        cover = np.clip(d * c.h + 0.5, 0, 1)
        paint(c, col, cover)
        paint(c, p["rim"], np.exp(-np.clip(d, 0, None) / 0.010) * cover * (0.08 + 0.62 * beam))
    return sw.finish(c, rng)


# --- what is made -----------------------------------------------------------

SCENES = {"backwater": backwater, "monsoon": monsoon, "dunes": dunes, "highsnow": high_snow, "silk": silk}

# The package's name, its glass hue, and each picture's accent (the "light"
# accent is for the light theme mode, "dark" for the dark one).
PACKAGES = {
    "backwater": ("ForgeBackwater", "Backwater", 130, {"light": "#47691B", "dark": "#BBDB7C"}),
    "monsoon": ("ForgeMonsoon", "Monsoon", 248, {"light": "#514A9E", "dark": "#BCB8F8"}),
    "dunes": ("ForgeDunes", "Dunes", 35, {"light": "#805500", "dark": "#F2C560"}),
    "highsnow": ("ForgeHighSnow", "High Snow", 208, {"light": "#0A678C", "dark": "#84D5F3"}),
    "silk": ("ForgeSilk", "Silk", 290, {"light": "#87309C", "dark": "#EAA6F4"}),
}


def metadata(scene):
    ident, name, hue, accent = PACKAGES[scene]
    return {
        "KPlugin": {"Authors": [{"Name": "forge-os"}], "Id": ident, "License": "CC-BY-SA-4.0", "Name": name},
        "X-Forge": {
            "times": {"morning": "light", "day": "light", "evening": "dark", "night": "dark"},
            "tintHue": hue,
            "pictures": {mode: {"dark": mode == "dark", "accent": accent} for mode in ("light", "dark")},
        },
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--size", default="3840x2160")
    ap.add_argument("--only", nargs="+", choices=list(SCENES))
    ap.add_argument("--mode", nargs="+", choices=["light", "dark"], default=["light", "dark"])
    ap.add_argument("--out", type=sw.Path, default=OUT)
    ap.add_argument("--flat", action="store_true", help="plain files <scene>-<mode> in --out, no packages")
    ap.add_argument("--png", action="store_true")
    args = ap.parse_args()
    w, h = map(int, args.size.split("x"))
    ext = "png" if args.png else "jpg"
    for scene in args.only or SCENES:
        package = args.out / PACKAGES[scene][0]
        for mode in args.mode:
            img = SCENES[scene](mode, w, h)
            path = args.out / f"{scene}-{mode}.{ext}" if args.flat else package / "contents/times" / f"{mode}.{ext}"
            sw.save(path, img)
            print(path, flush=True)
            if not args.flat and mode == "dark":
                sw.save(package / "contents/screenshot.png", cv2.resize(img, (640, 360), interpolation=cv2.INTER_AREA))
        if not args.flat:
            (package / "metadata.json").write_text(json.dumps(metadata(scene), indent=4) + "\n")


if __name__ == "__main__":
    main()
