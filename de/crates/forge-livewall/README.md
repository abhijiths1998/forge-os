# forge-livewall

Forge's live wallpaper: a GLSL shader or a looping video on the background
layer of every screen (wlr-layer-shell: Hearth and the Hyprland session
alike), behind the windows and over the still wallpaper.

```
hearthctl wallpaper live [list]        what's on, its settings, the shaders
hearthctl wallpaper live aurora        a shader by name, a .frag file, or a video
hearthctl wallpaper live off           back to the still wallpaper from before
hearthctl wallpaper live set fps=15 scale=0.5 fullscreen=on games=on battery=off low_battery=on battery_below=20 low_power=on
hearthctl wallpaper live set place=12.97,77.59     (place=auto: the timezone's again)
```
Patina has a Live page for the same, with a still picture of each shader. systemd runs it
(`forge-livewall.service`, at login and after a crash); with nothing set it
exits at once.

- **Shaders** (`shaders/`, installed to `/usr/share/forge/livewall/`;
  yours in `~/.local/share/forge/livewall/`): aurora, glass-blobs, rain,
  starfield, petals and still-valley (a lake valley under your own sun and
  moon), all original. GLSL ES 3.00 with
  `void mainImage(out vec4 c, in vec2 p)` and `iTime`, `iResolution`,
  `uAccent`, `uDark`, and the sky below. Drawn at `scale` (0.5; 0.1-2) of the
  screen and scaled to it: above 1 is supersampling (2 averages four pixels
  into each).
- **Hints**: a line among a shader's first ten, such as
  `// forge: fps=15 scale=2.0 max=3840 layer=5 height=0.62`:

  | hint | meaning |
  |---|---|
  | `fps`, `scale` | instead of the settings |
  | `max` | the drawn width is never more than this (the scale is lowered) |
  | `layer` | keep slow parts in a texture painted over this many frames (1-120) |
  | `height` | the layer's height as a part of the frame's (1) |

- **The layer** (`src/canvas.rs`): with `layer=N` the shader is compiled
  twice, after `#define FORGE_LAYER 1` (paints the layer: RGBA, alpha kept,
  linear, clamped to the edge; `iResolution` is the layer's size) and after
  `#define FORGE_LAYER 0` (the frame; also what a shader with no layer gets).
  The frame reads `uniform sampler2D uLayerA, uLayerB` and
  `uniform float uLayerMix`, as
  `mix(texture(uLayerA, uv), texture(uLayerB, uv), uLayerMix)`: A the layer
  before last, B the last one, the mix rising by 1/N a frame. One strip of the
  next is painted each frame, with all uniforms as they were when it began, so
  there are no seams and the cost is even; the layer runs about 2N frames
  behind. It is painted whole on the first frame, after a resize, after more
  than 5 s without a frame and when the sun jumps (another timezone).
- **Sky** (`src/sky.rs`), for shaders that follow the day:

  | uniform | value |
  |---|---|
  | `float uHour` | local clock time, 0-24 |
  | `vec2 uSun` | x: 0 at sunrise, 0.5 at solar noon, 1 at sunset, linear in hour angle past both; y: elevation in degrees (refraction included) |
  | `vec3 uMoon` | x, y likewise for the moon; z: phase, 0 new, 0.5 full, 1 new again |

  Near the poles the half day is held between 15° and 165° of hour angle.
  The place is `[live] place = "lat,lon"` in wallpapers.toml, else the city of
  the system timezone (`$TZ`, else /etc/localtime; zone1970.tab, zone.tab,
  aliases from tzdata.zi), else 25° N at 15° of longitude per hour of UTC
  offset. The timezone is looked at again every 30 s. Never the network.
- **Video**: libmpv's render API, loaded only when a video is asked for
  (install `mpv`): muted, looping, hardware decoding (`hwdec=auto-safe`).
- **Frames**: 30 a second by default (15 or 60 if asked), paced by a timer
  and the compositor's frame callbacks. Each frame is waited for on a GL
  fence, asleep, before the swap: left to the swap, NVIDIA's driver spins
  (Still Valley then cost 30 % of a core; so, 2 %).
- **Pausing** (`pause.rs`, on its own thread every 2 s, every second while
  paused): the screen locked, and as set: a full-screen window you can see
  (not minimized, not on another workspace), a game (`forge-game`), a battery
  below N % (on by default), any battery, power saver. A screen that is off
  asks for no frames, so none are drawn. Paused means no drawing at all; the
  last frame stays, and on waking the clock is read afresh.
- **Falling back** (`watchdog.rs`): a shader that will not compile, a GPU
  whose frames mostly take over 40 ms (or three quarters of a frame's time,
  if that is longer) even at half the size, and a shader that draws
  only black end forge-livewall with the still wallpaper left up. Why is in
  `$XDG_RUNTIME_DIR/forge/livewall-status`, which `hearthctl wallpaper live`
  and Patina show.
- **Tiers** (`/etc/forge/tier.json`): nothing turns a live wallpaper on by
  itself; Patina tells tiers 1 and 2 that a still one suits them better.
  Tier 4's monster mode draws at 60 while plugged in, whatever `fps` and the
  shader say.
- **Colours and glass**: the first frame (a shader at 8 s) is saved as a
  poster and made the still wallpaper, so the accent (colour from
  wallpaper) and hearth-comp's glass come from it and stay steady;
  hearth-comp leaves the live layer out of its blur (no blur per frame).
  Turning it off puts the still wallpaper from before back.
- **A moving day**: a shader that uses `uHour`, `uSun` or `uMoon` gets a new
  poster every 10 minutes, every 3 with the sun between -10° and 8°, and at
  once after a pause or sleep if it is overdue; not if you have set another
  picture since. With "follow wallpaper brightness", light and dark move when
  the posters turn from dark to light or back, and a switch by hand holds
  until then.

## Without a screen

```
forge-livewall --sky  [--at 2026-12-28T18:30] [--place lat,lon] [--zone Asia/Tokyo]
forge-livewall --shot out.png <source> [--size 1920x1080] [--time 8] [--raw] [--bench] [--at …] [--place …] [--zone …]
```
`--sky` prints the place, sunrise, solar noon, sunset, sun and moon. `--shot`
draws one frame of a shader on the GPU with no Wayland (EGL device or
surfaceless) and changes no settings. It draws as for a screen of `--size`
with the shader's hints (scale 1 without one), so supersampled and scaled
down; `--raw` never goes above 1. `--bench` then times 60 such frames,
layer strips included, and prints median, 95th centile and worst. `--at` is local time in `--zone` (or the
system's). The place is `--place`, else `--zone`'s city, else as above.

## Removing a copy installed by hand

Before 2.1, Still Valley could be had as a copy in your home folder. It
shadows the packaged one (your shaders come first), so after installing 2.1:

```
systemctl --user stop forge-livewall.service
rm ~/.config/systemd/user/forge-livewall.service.d/still-valley.conf
rmdir ~/.config/systemd/user/forge-livewall.service.d
rm ~/.local/bin/forge-livewall
rm ~/.local/share/forge/livewall/still-valley.frag
systemctl --user daemon-reload
hearthctl wallpaper live still-valley        # if it was on
```
Leave `~/.config/forge/wallpapers.toml`: its `[live]` settings, `place`
among them, carry over. Check with `systemctl --user cat forge-livewall`
(it should run `/usr/bin/forge-livewall`) and `hearthctl wallpaper live`
(still-valley from `/usr/share/forge/livewall`).

## Tested (29 Nov 2026, nested Hearth on the RTX 3050)
- Every shader compiles and draws; the poster becomes the wallpaper and
  the accent follows it; a full-screen window pauses it (CPU and GPU to 0)
  and it comes back; the Live page reads it and shows its cost.
- Cost while drawing (aurora, 30 fps, scale 0.5): about 2-4 % of one CPU
  core. The GPU share read by `nvidia-smi pmon` jumped between 5 and 40 %
  nested inside KDE (per-process sampling of a nested client isn't
  reliable): **measure it in a real Hearth session** before trusting the
  ~2 % goal; 15 fps halves the work.
- Not tried: video (mpv isn't installed on the dev laptop), the systemd
  unit (installing it would have drawn on the running KDE desktop), the
  battery and power-saver pauses, the Hyprland session, `just bench`.
