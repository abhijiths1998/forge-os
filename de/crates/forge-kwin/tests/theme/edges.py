#!/usr/bin/env python3
"""edges.py IMAGE x y w h: hard edges (big jumps between neighbours) per thousand pixels."""
import sys

from PIL import Image

x, y, w, h = map(int, sys.argv[2:])
px = Image.open(sys.argv[1]).convert("L").crop((x, y, x + w, y + h)).load()
jumps = sum(abs(px[i, j] - px[i + 1, j]) > 30 for j in range(h) for i in range(w - 1))
print(round(1000 * jumps / (w * h)))
