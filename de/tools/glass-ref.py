#!/usr/bin/env python3
"""The mockup's glass (docs/design/still-water: s.css and g.js) with nothing
on it, rendered by a headless Chromium browser: what hearth-comp's panes
should look like at the same places.

    glass-ref.py --out ref.png --wallpaper dusk.png [--light] PANE...
      PANE: thickness,x,y,w,h,radius   (thickness: thin, regular, thick)
"""
import argparse
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("--out", required=True)
parser.add_argument("--wallpaper", required=True)
parser.add_argument("--light", action="store_true")
parser.add_argument("panes", nargs="+")
args = parser.parse_args()

design = pathlib.Path(__file__).resolve().parent.parent / "docs/design/still-water"
browser = next((b for b in ("chromium", "brave", "google-chrome-stable") if shutil.which(b)), None)
if not browser:
    sys.exit("glass-ref.py: no Chromium browser")

panes = []
for spec in args.panes:
    kind, x, y, w, h, r = spec.split(",")
    r = float(r)
    panes.append(f'<div class="glass {kind.lower()}" data-r="{r}" style="left:{x}px;top:{y}px;width:{w}px;height:{h}px;border-radius:{r}px"></div>')

with tempfile.TemporaryDirectory(prefix="glass-ref.") as tmp:
    tmp = pathlib.Path(tmp)
    page = tmp / "ref.html"
    page.write_text(
        f"<!doctype html><meta charset=utf-8><style>{(design / 's.css').read_text()}</style>"
        f'<body class="{"light" if args.light else "dark"}" style="background-image:url(file://{pathlib.Path(args.wallpaper).resolve()})">'
        f'<svg id="defs" width="0" height="0"></svg>{"".join(panes)}<script>{(design / "g.js").read_text()}</script>'
    )
    out = pathlib.Path(args.out).resolve()
    out.unlink(missing_ok=True)
    # A home and profile of its own: nothing of the user's browser. The
    # profile is kept, as a browser's very first headless run can hang.
    profile = design.parents[2] / "target/glass-ref-profile"
    profile.mkdir(parents=True, exist_ok=True)
    command = [browser, "--headless=new", "--no-first-run", f"--user-data-dir={profile}", "--hide-scrollbars",
               "--force-device-scale-factor=1", "--window-size=1920,1080", "--timeout=8000", f"--screenshot={out}", page.as_uri()]
    for attempt in (1, 2, 3):
        try:
            subprocess.run(command, env={"HOME": str(tmp), "PATH": os.environ["PATH"]}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
        except subprocess.TimeoutExpired:
            pass
        if out.exists():
            break
    else:
        sys.exit("glass-ref.py: the browser wrote no picture")
