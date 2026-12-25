# Make ForgeDE beautiful: Still Water, a liquid glass desktop

You are working in my repo, `forge-os`. The desktop is in `de/`: `forge-comp`
(Rust, Smithay compositor), `forge-daemon` (Rust), `forge-shell` and
`forge-de-settings` (Flutter, sharing `apps/forge_ui`). I run Arch on an
NVIDIA RTX 3050 laptop.

**The goal is a desktop so good-looking that people ask what it is.** Real
liquid glass over calm, luminous wallpapers. It must also never crash or
freeze: beauty is the headline, stability is the floor.

## The target

The design is already done. Open these with your image reader and study them
before writing code. They are in `de/docs/design/still-water/`:

| File | Shows |
|---|---|
| `desktop-rest.png` | Desktop at rest, dark |
| `desktop-dusk.png` | Files window and quick settings, dark |
| `desktop-day.png` | Launcher, light |
| `desktop-*.html`, `s.css`, `g.js` | The working mockup: exact sizes, colours and the lens |
| `dusk.png`, `day.png`, `wall.py` | The two wallpapers and the script that draws them |

Match them. Where this text and the images differ, the images win. If
something can't be matched, tell me and show the closest result.

## How to work

1. Build one step, run `just nested`, take a screenshot with
   `forgectl screenshot`, and **look at it next to the reference**.
2. List every visible difference: spacing, opacity, edge light, blur, weight,
   colour, alignment. Fix them and compare again. Do at least three rounds on
   each surface. "It compiles" is not done; "it looks like the picture" is.
3. After each step, show me the reference and the result side by side, then
   wait for my yes before the next step.

Use a branch per step. Don't push, install or change system files without
asking. Improve the existing code; no rewrite and no new toolkit.

## Design rules

- **The wallpaper is the hero.** The interface floats on it in small pieces.
  No full-width bar, no solid slabs, no wall of widgets.
- **Glass is one material** in three thicknesses, everywhere.
- **One accent at a time**, taken from the wallpaper. Only for "on" and "here".
- **Quiet text.** Two weights in most places, two text colours, no all caps.
- **Concentric corners.** Inner radius = outer radius minus the gap.
- **Space over lines.** Separate with space or a faint fill, never dividers.
- **No** neon, rainbow edges, thick borders, heavy black shadows, glow on
  text, or gradients on buttons. App icons are the only colourful objects.

## The glass

Sizes are logical pixels. Multiply by the output scale.

| | Thin | Regular | Thick |
|---|---|---|---|
| Used for | panel pills, dock, small widgets | windows | launcher, quick settings, menus, notifications |
| Blur (sigma) | 5 | 15 | 20 |
| Lens band at the edge | 13 | 24 | 24 |
| Largest bend | 34 | 64 | 64 |
| Tint, dark `rgb(24,28,52)` | 20 % | 42 % | 50 % |
| Tint, light `rgb(244,249,246)` | 34 % | 50 % | 56 % |

Every pane is drawn in this order:

1. **Backdrop**, blurred, saturation 1.45.
2. **Lens.** Near the rim, sample the blurred backdrop from further inside, so
   the edge bends the scene as thick glass does. Strength is
   `(1 + d / band)^2.2`, where `d` is the signed distance to the rounded edge
   (negative inside). It is zero past the band. `g.js` has the working version.
3. **Tint** from the table.
4. **Sheen**: white from the top left, 13 % fading to 2 % by 38 % of the way.
5. **Lit rim**, 1.3 px, at 150 degrees: white 85 % at the top left, 16 % at
   28 %, 7 % at 62 %, 42 % at the bottom right. This sells the effect most.
6. **Inner glow** along the bottom edge: white 28 %, very soft.
7. **Shadow**: large, soft, navy, never black. Offset 18, blur 50, 42 %; for
   thin panes offset 8, blur 26, 32 %.
8. **Fine grain** under 1 %, only to stop banding.

What to change in the code:

- `glass.rs`: the `PANE` shader has blur, tint, saturation and grain only. Add
  the lens, sheen, rim and glow. It already has the rounded distance function.
- `theme.json` has `blur`, `saturation`, `lensWidth`, `lensStrength`, `bevel`,
  `grain` and `menuOpacity`, but `forge-comp` ignores them and uses constants.
  Wire them in, with this table as the new defaults.
- **The launcher and quick settings aren't glass today.** `GlassPanel` in
  `shell/lib/widgets/common.dart` paints 94 % opaque, and `render.rs` gives
  `forge-overlay` no pane. The shell must tell the compositor where its panels
  are and how round they are. Then the compositor draws the glass and Flutter
  paints only the content.
- Windows and the panel blur the wallpaper only. Overlays blur what is really
  behind them, including windows, while they are open.
- Don't draw the rim in both Flutter and the compositor.

Shader safety: valid GLSL ES 1.00, no large intermediate values (`glass.rs`
documents a 16-bit overflow that painted dark wedges on NVIDIA), clamp samples
at screen edges, and fall back to a plain tinted pane if compiling fails.

## Colour and type

| | Dusk (dark) | Morning (light) |
|---|---|---|
| Text | `#F3F1F6` | `#14302F` |
| Secondary text | same, 72 % | same, 77 % |
| Accent | `#F4B08F` | `#1F6D6B` |
| Text on accent | `#2A1A22` | `#FFFFFF` |
| Fill | white 10 % | white 35 % |
| Selected fill | white 18 % | white 55 % |

Plus Jakarta Sans, already in the repo. 14 body, 12.5 secondary, 15.5 launcher
results, 25 launcher input, 148 desktop clock at weight 300 with -0.045 em
spacing. Body 500, emphasis 650. Tabular figures for anything that changes.
Text needs 4.5:1 contrast on real wallpapers: if the area behind a pane is too
bright or busy, raise the tint, never add a text outline.

Icons: one line set, 1.75 stroke, 16 to 18 px. App icons: squircle with a
radius of 29 % of its size, soft two-tone fill, light top edge.

## Surfaces

- **Panel**: three separate pills, 38 high, 12 from the top, 14 from the
  sides. Left: Forge mark and the workspace minimap. Centre: date and time.
  Right: Wi-Fi, Bluetooth, sound, battery.
- **Workspace minimap** (idea from Pond Linux): each workspace shows its
  windows as 20 px app icons, the current one on a brighter fill, then a plus.
  Click to go, drag an icon to move a window.
- **Dock**: centred, 16 from the bottom, icons 50, gap 12, radius 26. A 5 px
  dot under running apps. Hover lifts an icon by 4 px, with no fisheye zoom.
- **Launcher**: 680 wide, radius 28, about a quarter of the way down. Input on
  top without a box, rows with a radius of 17. Grows as results arrive.
- **Quick settings**: 384 wide, radius 26, under the right pill. Four tiles,
  two 44 px sliders with the icon inside, now playing, power profile.
- **Windows**: radius 18, one sheet of glass, sidebar slightly lighter with no
  divider. Three plain 12 px dots, the first in the accent colour. Symbols
  appear on hover, with a hit area of at least 28 px. Unfocused windows lose
  some rim light and shadow, not legibility.
- **Notifications**: thick glass, top right, one line of title, two of text.
- **Lock and login screens**: the big thin clock, the wallpaper, and one glass
  password pill. Small Forge shapes instead of dots, chosen at random and
  unrelated to the keys typed.
- **Desktop at rest**: clock, date, dock, and now playing only while something
  plays. Everything else is off by default.

## Motion

Things feel like they have weight and settle; they never bounce about.

- Panels grow from what opened them: scale 0.96 to 1 with a fade, about
  240 ms in and 160 ms out. Springs with almost no overshoot.
- Windows open from 0.97, close to 0.97 with a fade, and minimise into their
  dock icon.
- Hover and press: 120 ms. Pressing scales to 0.97.
- The lens follows a moving pane live; that is what makes it look liquid.
- Every animation can be interrupted and reversed from where it is. Respect
  the animation-off setting.

## Wallpapers

`dusk.png` and `day.png` are the first pair, **Still Water**. Turn `wall.py`
into a clean generator that draws true 3840x2160, not an upscale.

1. Add **dawn** and **night** to make four times of day, and connect them to
   the existing `[times]` support as the dynamic wallpaper and new default.
2. Add five more original scenes, each light and dark, in the same hand:
   **Backwater** (palms and still water), **Monsoon** (hills behind rain),
   **Dunes**, **High Snow**, **Silk** (abstract folds of light).
3. The style: big simple shapes, haze between layers, one light source, three
   or four related colours, calm top and bottom edges where the panel and dock
   sit. No banding, no noise, no clutter, and no AI-looking detail.
4. Ship them in the existing `/usr/share/wallpapers/Forge<Name>/contents/`
   layout, each with its own accent colour. The desktop takes that accent when
   the wallpaper changes, over the same crossfade.
5. Crossfade over 600 ms. Keep the old picture until the new one is decoded;
   today the old one is dropped first, which can flash a blank colour.

Show me a contact sheet of all of them before adding any to the image.

## Stability floor

These apply to every step:

- Run `just test`. An idle desktop draws nothing. An unchanged wallpaper is
  never blurred twice. Aim for under 4 ms a frame at 120 Hz on my GPU.
- A failed effect falls back to a plainer look, never a black or missing one.
- Hyprland stays my default session until I say otherwise.

I found these by reading the code. Nobody has reproduced them. Confirm, fix
and test each one in step 6, before I use this as my real session:

- `udev.rs`: after a VT switch or suspend, `queued` can stay true and `dirty`
  false, so the screen may never redraw. Resume should reset both.
- `udev.rs`: a failed `render_frame` or `queue_frame` isn't retried.
- `udev.rs`: `screen_connected` leaves a ghost output if setup fails, and
  starting with no screen connected ends the session.
- `state.rs`: `dispatch_clients(state).unwrap()` can end the session.
- `wallpaper.rs`: a broken picture is decoded again on every new frame.
- `session/systemd`: the shell can hit systemd's default restart limit and
  stay dead. Set explicit limits and a growing delay.
- After two crashes within a minute of login, start with effects off and offer
  to turn them back on.

## Steps

1. **Glass**: the shader and theme values, shown on the panel and one window.
2. **Wallpapers**: Still Water in four times of day, accent, crossfade.
3. **Panel and dock**, with the workspace minimap.
4. **Launcher, quick settings, notifications** as real glass.
5. **Windows, lock screen, motion.** Then the other wallpapers.
6. **Hardening**: the list above, then `de/tools/soak.sh`, a 2-hour scripted
   nested run that opens, drags, snaps and closes windows, toggles every
   surface, changes themes and kills clients. It fails on a crash, a stuck
   loop or growing memory. Then write me a checklist for the real laptop:
   suspend, VT switch, lid, external monitor, lock, a fullscreen game.

**Start with step 1.** First look at the reference images and tell me, in a
few lines, what makes the glass in them work and what ForgeDE's glass lacks
today. Then build it.
