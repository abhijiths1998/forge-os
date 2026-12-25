#!/usr/bin/env python3
"""pixels.py IMAGE #RRGGBB [top-rows]: how many pixels have (about) that colour."""
import sys

from PIL import Image

image = Image.open(sys.argv[1]).convert("RGB")
if len(sys.argv) > 3:
    image = image.crop((0, 0, image.width, min(int(sys.argv[3]), image.height)))
want = tuple(int(sys.argv[2].lstrip("#")[i:i + 2], 16) for i in (0, 2, 4))
print(sum(n for n, c in image.getcolors(image.width * image.height) if all(abs(a - b) <= 3 for a, b in zip(c, want))))
