# Step 9: the Meniscus terminal

The user asked for: "checkout the meniscus terminal artifact and build the
exact thing for forge". Reference: meniscus/meniscus.html (their own page,
version 1798282713-8f46). It wins over this text. Its shaders, colours, sizes
and spring constants are copied, not re-imagined.

It is a page with a pretend shell and files in memory. Here it is a real
terminal: the user's shell, real files, any program.

## Shape

A look of Forge Terminal (GTK4, VTE, C), not a second terminal: tabs, splits,
search, links and settings stay. `forge-terminal --meniscus`, its own entry
"Meniscus" in the launcher, and a "look" setting to make it the default.

## Copied exactly

- The two shader passes in a GtkGLArea behind VTE: flowing light (BG) at 0.6
  scale with mipmaps, then the glass (FG): bend 54, rainbow 26, frost 42,
  tension 34, 30 px edge, lit rim, shadow. GLSL ES 3.00 as written.
- Two pieces of glass: the terminal (radius 30, up to 920x600, padding
  18/24/22) and the bar (radius 29) with clock, date and five theme buttons.
  Dragged by the header or the bar, on springs (260/21 to move, 300/25 to
  resize), stretching with speed, fusing when they meet; double click returns.
- Ripples: 0.4 at the cursor for a key, 1.3 for Enter and for a theme.
- Themes reef, ember, glacier, kelp, ink, fading at the same rate; the choice
  is kept.
- Martian Mono (OFL, shipped with its licence), 13 px on 1.7, width 87.5 %;
  the ❯ prompt in the highlight colour, bold commands, soft text shadow, text
  fading out under the header.
- fastfetch with the five lit logos (planet, knot, drop, gem, helix), same
  maths, drawn at 960 and scaled down, beside real details of this computer.
  VTE has no pictures: the logo is drawn over reserved rows and scrolls with
  them. The colour strip below.

## Where a real terminal differs

- The prompt is where the shell puts it, not in a fixed line at the bottom.
  Full-screen programs (vim, btop) get the whole pane.
- ls, cd, grep and the rest are the real ones. The page's own commands come as
  one helper that takes no names from the user's shell: `meniscus theme|chart|
  calc|fetch`. The prompt and `fastfetch` styling apply only inside this look;
  the user's zsh files are not touched.
- The 16 ANSI colours are made from the theme, readable (4.5:1) on the glass.
- A sixth theme, "Forge", follows the desktop's accent. Reef stays the default,
  as on the page.

## Rules

- The light moves while the window is focused and in use. After 20 s without a
  key, pointer or output it eases to a stop; unfocused, covered or locked it
  draws nothing. Reduced motion: still, no springs, no ripples.
- Under 4 ms of GPU a frame at 1080p on the user's card; the page's own quality
  step-down is kept.
- No GL: the page's plain fallback look, never a black window.
- Typing is never later than in Forge Terminal: the glass doesn't hold up VTE.

## Done when

Side by side with the page at the same size, theme and time value: shader
output within 2 levels on average for each theme; layout within 1 px; at least
three rounds of pictures; drag, fuse and theme changes checked as frame strips;
vim, btop, a 100 000 line output, resize, tabs and splits all work.

## How it is built (decided 26 December 2026)

Branch `still-water/9-meniscus`, from 10-motion. The user moved this step ahead
of the launcher (11). All in `apps/forge-terminal`, in C.

- **The window is the page's viewport**: the light fills it, the two pieces of
  glass float on it. Default size 1000x800 (btop needs 24 rows);
  at 1000x720 the rectangles are the page's, and the glass grows with the window
  instead of stopping at 920x600. Dragging the bare light moves the
  window; dragging the header or the bar moves the glass, as on the page.
- **Header**: "Meniscus" and the folder, as on the page. With two or more tabs
  their chips stand at its right end; the window dots fade in there only while
  the pointer is over the header. At rest with one tab it looks like the page.
- **Units**, each committed when it works:
  1. `src/meniscus-gl.c/.h`: the two passes, ripples and quality step-down, with
     no widgets, and `tests/meniscus-shot.c`, which draws a given state to a PNG.
     Checked against the page in headless Brave.
  2. `src/meniscus.c/.h`: the desk widget (GtkGLArea below, terminal pane and bar
     above, moved with transforms), springs, dragging, themes, idle rules, the
     ANSI colours, the font; `--meniscus` in main.c; plain fallback look.
  3. The `meniscus` helper (theme, chart, calc, fetch), the five logos, the
     prompt, the launcher entry, the `look` setting, packaging, README.
  4. Pictures and strips against the page, vim/btop/100 000 lines, tabs, splits.
- The normal look must not change by a pixel or a millisecond: every branch is
  on the window's look, and the drop-down never uses it.

## Changed after the plan (27 December 2026)

The user: "meniscus looks out of place with the rest of the ui - fix it". The
window no longer paints its own slab, rainbow edge or lit pill, and its chrome is
no longer the page's. forge-comp's glass shows as behind every other window
(plus 24 % navy for reading, 62 % on the light theme), and the header, dots, type
and fills are forge_ui's. Martian Mono, the colour themes, the fetch screen and
the pill's contents stay. Tab chips show from two tabs on.
