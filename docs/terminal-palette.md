# The terminal palette from the accent

Forge Terminal, the zsh prompt (`theme.sh` from `forge-theme-sync`) and
Forge Code's Neovim all make their 16 ANSI colours with the algorithm
below, so changing the accent changes all three the same way. It is
implemented three times, once per language, and kept in step by shared test
vectors:

| Where | Function |
|---|---|
| `apps/forge-terminal/src/theme.c` | `forge_ansi_for()` |
| `profile/airootfs/usr/local/bin/forge-theme-sync` | `terminal_palette()` |
| `packages/forge-code/nvim/lua/forge/palette.lua` | `M.ansi()` |
| Test vectors | `apps/forge-terminal/tests/palette-vectors.json` |

The vectors sit with the terminal because its package builds from that
folder alone. `meson test` (C) and `tests/test_terminal_palette.py`
(Python, and Lua through `nvim -l`) check every implementation against
them. To change the algorithm: change all three, then
`forge-theme-sync --palette-vectors > apps/forge-terminal/tests/palette-vectors.json`.

Why not one program the others call: the terminal would have to start a
process for every new window and every theme change, and Neovim at every
start. The algorithm is about 60 lines; three copies with shared vectors
cost less than that.

## theme.json
`"terminalPalette"`: `"accent"` (the default, below) or `"classic"` (the
fixed navy and light sets Forge Terminal had before; Neovim and the prompt
keep their earlier colours too). Anything else counts as `"accent"`.

## Input
The accent (`#rrggbb`) and dark/light.

## Steps
All maths in double precision. Colours are HSL with the hue in degrees and
saturation and lightness in percent; HSL → RGB is the usual CSS formula.

1. **The accent's hue.** `H` = the accent's HSL hue, `S` = its saturation.
   If `S < 10`, the accent is a grey: `k = 0`, else `k = 1`. Every
   saturation marked `·k` below is multiplied by `k` (greys give neutral
   surfaces), and a grey accent doesn't move the blue, magenta and cyan.
2. **Tinting a hue toward the accent:** `toward(base) = base + clamp(d / 2, -25, 25)`,
   where `d = ((H − base + 540) mod 360) − 180` (the short way round), then
   `mod 360`. With `k = 0` it's `base`.
3. **The starting colours** (hue, saturation, lightness):

   | | Dark | Light |
   |---|---|---|
   | background | H, 23·k, 13.7 | H, 30·k, 96 |
   | foreground | H, 30·k, 93 | H, 25·k, 18 |
   | 0 black | H, 20·k, 22 | H, 25·k, 20 |
   | 1 red | 355, 80, 70 | 355, 70, 44 |
   | 2 green | 140, 50, 66 | 140, 55, 30 |
   | 3 yellow | 40, 80, 70 | 38, 85, 34 |
   | 4 blue | toward(222), 85, 74 | toward(222), 70, 46 |
   | 5 magenta | toward(295), 65, 76 | toward(295), 50, 44 |
   | 6 cyan | toward(185), 60, 68 | toward(185), 75, 30 |
   | 7 white | H, 18·k, 82 | H, 15·k, 40 |
   | 8 bright black | H, 14·k, 46 | H, 12·k, 56 |
   | 9–14 | 1–6 after step 4, lightness + 8 (at most 95) | 1–6 after step 4, lightness − 6 (at least 5) |
   | 15 bright white | H, 30·k, 97 | H, 30·k, 99 |

   Red, green and yellow keep fixed hues, so they still mean what they mean.
   In light mode the bright colours are darker, not lighter: lighter would
   fade into the background. The bright ones start from the normal ones'
   final lightness, so contrast correction never makes the two the same.
4. **Contrast.** Colours 0–8, then 9–15. Each colour is checked against the background with WCAG's
   contrast ratio (relative luminance from the 8-bit values of step 5).
   While it's below its target, its lightness moves 1 away from the
   background's (up in dark mode, down in light), at most 100 times.
   Targets: 4.5 for every colour, 3 for 8 (bright black). Exempt: 0 in dark
   mode and 15 in light mode, the colours meant to sit near the background.
   The contrast is against the opaque background; over the glass the
   terminal's real background varies a little.
5. **Rounding.** Each channel: `floor(v × 255 + 0.5)`, clamped to 0–255,
   written as lowercase `#rrggbb`.

## Output
`background`, `foreground` and `ansi[0..15]`. The cursor is the accent and
the selection the background mixed 38 % toward the accent (the terminal's
own; not part of the vectors).
