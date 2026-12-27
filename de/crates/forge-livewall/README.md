# forge-livewall

Forge's live wallpaper: a GLSL shader or a looping video on the background
layer of every screen (wlr-layer-shell: ForgeDE and the Hyprland session
alike), behind the windows and over the still wallpaper.

```
hearthctl wallpaper live [list]        what's on, its settings, the shaders
hearthctl wallpaper live aurora        a shader by name, a .frag file, or a video
hearthctl wallpaper live off           back to the still wallpaper from before
hearthctl wallpaper live set fps=15 scale=0.5 fullscreen=on games=on battery=off battery_below=20 low_power=on
```
Patina has a Live page for the same. systemd runs it
(`forge-livewall.service`, at login and after a crash); with nothing set it
exits at once.

- **Shaders** (`shaders/`, installed to `/usr/share/forge/livewall/`;
  yours in `~/.local/share/forge/livewall/`): aurora, glass-blobs, rain,
  starfield, petals, all original. GLSL ES 3.00 with
  `void mainImage(out vec4 c, in vec2 p)` and `iTime`, `iResolution`,
  `uAccent`, `uDark`. Drawn at `scale` (0.5) of the screen and stretched.
- **Video**: libmpv's render API, loaded only when a video is asked for
  (install `mpv`): muted, looping, hardware decoding (`hwdec=auto-safe`).
- **Frames**: 30 a second by default (15 or 60 if asked), paced by a timer
  and the compositor's frame callbacks.
- **Pausing** (`pause.rs`, every 2 s on its own thread): the screen locked,
  and as set: a window full screen, a game (firebrand-daemon), on battery or
  below N %, power saver. Paused means no drawing at all; the last frame
  stays.
- **Colours and glass**: the first frame (a shader at 8 s) is saved as a
  poster and made the still wallpaper, so the accent (colour from
  wallpaper) and hearth-comp's glass come from it and stay steady;
  hearth-comp leaves the live layer out of its blur (no blur per frame).
  Turning it off puts the still wallpaper from before back.

## Tested (29 Nov 2026, nested ForgeDE on the RTX 3050)
- Every shader compiles and draws; the poster becomes the wallpaper and
  the accent follows it; a full-screen window pauses it (CPU and GPU to 0)
  and it comes back; the Live page reads it and shows its cost.
- Cost while drawing (aurora, 30 fps, scale 0.5): about 2-4 % of one CPU
  core. The GPU share read by `nvidia-smi pmon` jumped between 5 and 40 %
  nested inside KDE (per-process sampling of a nested client isn't
  reliable): **measure it in a real ForgeDE session** before trusting the
  ~2 % goal; 15 fps halves the work.
- Not tried: video (mpv isn't installed on the dev laptop), the systemd
  unit (installing it would have drawn on the running KDE desktop), the
  battery and power-saver pauses, the Hyprland session, `just bench`.
