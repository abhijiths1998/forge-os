# The Forge cast

Eight original characters, drawn as simple flat-vector chibis (big head,
simple face, one signature prop each). They're Forge's own designs; none is
based on an existing character.

| File | Character | Prop |
|---|---|---|
| `shonen_fighter.svg` | Shonen Fighter | a glowing fist, accent headband |
| `mecha_pilot.svg` | Mecha Pilot | headset fins, a helmet under the arm |
| `wandering_ronin.svg` | Wandering Ronin | a straw hat, a sword over the shoulder |
| `magical_girl.svg` | Magical Girl | a star wand |
| `cyberpunk_hacker.svg` | Cyberpunk Hacker | a glowing visor, a floating screen |
| `yokai_guardian.svg` | Yokai Guardian | a fox mask, a paper lantern |
| `sky_pirate.svg` | Sky Pirate | a feathered hat with goggles, a spyglass |
| `idol_singer.svg` | Idol Singer | a microphone, a star clip |

Each SVG sets its colours as CSS variables at the top: `--accent` (the
theme's accent), `--skin`, `--hair`, `--outfit`. Change a character's
look there; `generate.py` sets `--accent` and writes the colours out
before rendering, so any SVG renderer gives the same result.

## Making the images
```sh
python3 branding-source/cast/generate.py               # logos + wallpapers
python3 branding-source/cast/generate.py --logos-only
python3 branding-source/cast/generate.py --accent '#E5484D' --logos-dir ~/.local/share/forge/logos
```
Needs `rsvg-convert` (librsvg), Pillow and numpy.

- **Fetch logos**: `de/crates/forge-fetch/data/logos/<name>.dark.png` and
  `.light.png`, 256 px, the character on a soft glass badge over
  transparency, plus `logos.json` (each one's title and its own colour,
  which forge-fetch's "match" rotation compares with the accent). ForgeDE's
  package installs them to `/usr/share/forge/logos/`. Commit them after
  changing the art.
- **Wallpapers**: `out/cast-wallpaper-{light,dark}-WxH.png` at 1080p, 1440p
  and 4K, the cast on glass tiles (not committed).

`--accent` makes the logos in another accent; put them in
`~/.local/share/forge/logos/` and they replace the shipped ones.

## Your own art
Drop PNG, WebP or SVG files into `~/.local/share/forge/logos/`. They join
the fetch's rotation at once (`forge-fetch --logos` lists them, marked
"yours"); a file with a cast name (`sky-pirate.png`) replaces that
character. For separate light and dark versions, name them
`name.dark.png` and `name.light.png`. A square picture with a transparent
background works best; it's drawn about 30 by 15 cells. When better
hand-drawn cast art exists, it replaces these files the same way: same
names, same sizes.
