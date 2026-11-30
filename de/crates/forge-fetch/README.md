# forge-fetch

Forge's fetch screen: fastfetch with Forge's presets, logo and theme
colours. Forge Terminal shows it at the top of each new tab
(`fetchOnStart` in `~/.config/forge/terminal.json`); run it any time as
`forge-fetch` or `forgectl fetch`.

```
forge-fetch                  the default preset (glass)
forge-fetch --preset minimal glass, minimal, ascii, or one of yours
forge-fetch --list           the presets, the default marked
forge-fetch --default NAME   make NAME the default (~/.config/forge/fetch.toml)
forge-fetch --timing         how long it took, on stderr
forge-fetch --protocol P     chafa, kitty, sixel or ascii instead of detecting
forge-fetch --logos          the logos, the rotation, the last one shown
forge-fetch --logo NAME      this once with that logo
forge-fetch --next           the next logo in order, whatever the rotation
forge-fetch --logo-mode M    sequence, random, match or fixed:NAME
```

## Logos
The pool: `/usr/share/forge/logos/` (Forge's emblem and the eight cast
characters from `branding-source/cast`) and `~/.local/share/forge/logos/`
(yours: PNG, WebP or SVG; drop one in and it's in the next fetch; a file
with the same name as a shipped logo replaces it). `name.dark.png` and
`name.light.png` are one logo; the one matching the theme is shown.

The rotation (`logo` in `~/.config/forge/fetch.toml`):
- `sequence` (default): each fetch shows the next by name, so new terminals
  go round the cast;
- `random`: any logo but the last three shown;
- `match`: the logo whose colour is nearest the accent (the cast's own
  colours are in `logos.json`; your logos are measured once with
  ImageMagick and remembered);
- `fixed:NAME`: always that one.

The last three shown are in `~/.local/state/forge/fetch-logo`.

## Presets
fastfetch JSONC files named `forge-<name>.jsonc`, in
`~/.local/share/forge/fastfetch/` (yours, which win on a name clash) and
`/usr/share/forge/fastfetch/` (from `data/fastfetch/` here):

- **glass** (default): the logo, then three boxes (System, Hardware,
  Desktop) with Nerd Font icons, titles in the accent, keys dim, and a row
  of colour dots. Terminals under 78 columns get minimal instead.
- **minimal**: a small logo and six lines.
- **ascii**: Forge's emblem in text, for terminals that can't show pictures
  (the Linux console, or no chafa). No icons.

A preset can use `@os@`, `@shell@`, `@session@`, `@theme@`, `@mode@`,
`@accent@`, `@terminal@`, `@font@` and `@thermal@`; a row whose value isn't
known is left out. Boxes are drawn with custom modules (`╭─ Title`, keys
starting with `│`, a `╰` line); forge-fetch adds the right edges, at one
width for all boxes, because fastfetch can't pad values.

## Colours
Box titles take the accent, keys and edges the dim colour, values the
terminal's text colour, all from `~/.config/forge/fastfetch/colors.jsonc`,
which forge-theme-sync's `fastfetch` target writes from theme.json and the
terminal palette (`docs/terminal-palette.md`). In ForgeDE, forge-daemon
runs forge-theme-sync when theme.json changes. Without the file: the
accent from theme.json and the terminal's bright black.

## Pictures
| Terminal | How the logo is drawn |
|---|---|
| Forge Terminal, other VTE terminals | chafa's coloured blocks (VTE 0.84 has no sixel, and VTE never had the kitty protocol) |
| kitty, Ghostty, WezTerm, Konsole | kitty protocol (fastfetch's kitty-direct) |
| foot | sixel |
| Linux console, or no chafa | the ascii preset |

chafa's rendering (blocks, sextants and wedges) is cached in
`~/.cache/forge/fetch/` per logo, size and file date, so a warm start does
no image work. For kitty and sixel, an SVG or WebP logo is converted to PNG
once (rsvg-convert, ImageMagick) and cached too.

## Speed
About 8 ms warm on the dev laptop (Ryzen 5 7235HS): 1–2 ms preparing, the
rest fastfetch (`--timing`). The firmware thermal profile is the slow
part (~100 ms to read on this laptop), so outside ForgeDE (where
forge-daemon answers at once) the fetch shows the value the previous one
found, and a detached `forge-fetch --refresh-thermal` reads it again.

## Tested (29 Nov 2026)
- `cargo test -p forge-fetch`: box edges (after a logo, past escape codes
  and picture moves, wide characters, cut to the terminal's width, one
  width for all boxes), JSONC, placeholders, detection, the shipped
  presets parse.
- Timing for every preset; the glass layout through the kitty path (as
  text); in nested ForgeDE, a new Forge Terminal tab shows the fetch, then
  the prompt; the drop-down and splits don't.
- In nested ForgeDE with chafa: the emblem and cast logos beside the
  boxes, and new tabs going round the cast.
- The rotation modes, `--logos`, `--logo`, `--logo-mode` and a dropped-in
  PNG of one's own, from the command line.
- Not tried in person: kitty, Ghostty, foot and the Linux console.
