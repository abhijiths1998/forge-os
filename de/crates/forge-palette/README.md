# forge-palette

Colours from a wallpaper, Material 3 style (the `material-colors` crate):
the picture shrunk to 128 px, quantised (Celebi), scored for its
representative "source" colour, and light and dark schemes made from it
(primary, secondary, tertiary, surface, on-surface, outline), plus whether
the picture is mostly dark. Cached in `~/.cache/forge/wallpapers/` by path,
size and date.

Speed (Ryzen 5 7235HS): 147 ms for a 3840×2160 PNG the first time, 5 ms
from the cache (both through `hearthctl wallpaper palette`).

Tested: `cargo test -p forge-palette` (made-up pictures: a red one gives a
red source, the colourful part wins over grey, dark/light, grey falls back
to Forge's accent, the cache).
