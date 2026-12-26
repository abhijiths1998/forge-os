# Step 10: window motion

The user asked for: "check this for ANIMATIONS alone and create option for this
in forge theme app". Reference: motion/motion.html (their page "Glass window
motion", version 1798290143-4e1e). Only the movement is taken from it: not its
glass, dock, wallpaper or apps. Durations, curves and constants are copied.

## What is copied

- Open and close, each its own choice: Pop .38 s, Drop .62, Fold .5, Screen .46,
  Blinds .62 (9 rows), Slices .58 (9 columns), Shatter .95 (shards), Swirl .85
  (tiles), Random.
- Minimise, back out of the dock the same way: Pour .62 (30 strips), Shrink .32,
  Fold .46, Stream .8 (tiles), Spin .62, Random. The dock icon gives when the
  window lands. Random never repeats the last one.
- The spring (frequency 16.5, damping 1 - .0068 x bounce) for snap, tile,
  maximise and restore; the sideways lean and the throw while dragging.
- Bounce 0-100 % (42), speed 10-200 % (100).
- Everything can turn round halfway: open during close, restore during minimise.

## Where

- forge-comp (anim.rs, render.rs, fade.rs): pieces are drawn from one texture of
  the window with its glass, in a single draw call with a mesh, not one element
  per piece. The real geometry, input and clients never change, as today.
- Forge Themes: a "Motion" page. Open, Close, Minimise; a tile per effect; the
  bounce and speed sliders with the spring's curve; a preview window in the app
  that plays the choice, and "Try it on this window". Presets: Still Water
  (today's calm motion, stays the default), Glass (the page's: Drop, Shatter,
  Pour, 42 %, 100 %), Off.
- theme.json holds it (`motion`), read live. Unknown or missing values mean
  today's motion. Changing the theme's colours never changes the motion.
  Settings' animation switch and speed keep working and win when off.

## Rules

- Off, reduced motion, or effects off after a crash: no movement.
- 4 ms a frame at 120 Hz at 1080p for one window; if frames run late the effect
  ends early instead of stuttering. Textures are freed when it ends.
- Nothing on screen waits for an animation: a closed window gives the keyboard
  on at once, and a click goes to what is really there.
- Fullscreen games, menus, tooltips, the launcher and the lock screen keep their
  own motion. Dialogs and small windows use Pop.
- After the last frame an idle desktop draws nothing. No dock: minimise goes to
  the panel's edge.

## Done when

Every effect is compared with the page as strips at the same times (0, 20, 40,
60, 80, 100 %), three rounds; interrupted halfway in both directions; ten windows
closed at once; the soak test passes with Random everywhere.

## theme.json

```json
"motion": {
  "open": "drop",
  "close": "shatter",
  "minimise": "pour",
  "bounce": 42,
  "speed": 100
}
```

- `open`, `close`: `pop`, `drop`, `fold`, `screen`, `blinds`, `slices`,
  `shatter`, `swirl` or `random`.
- `minimise` (and restore): `pour`, `shrink`, `fold`, `stream`, `spin` or
  `random`.
- `bounce`: 0 to 100 (the page: 42). Present, the spring for snap, tile,
  maximise and restore, the drag lean and the throw are on; absent, those move
  as they always have. Effects named without it use 42.
- `speed`: 10 to 200 percent (100), over the effects and the spring only.
- A key that is missing, or a value that isn't one of these, means today's
  Still Water motion for that part. No `motion` at all: everything as before.
- Forge Settings' animation switch and speed (and theme.json `animations`) come
  first: off is off, and their speed multiplies `speed`.
- Read live: a save applies to the next movement.

Presets: Still Water = no `motion` key. Glass = the example above. Off =
`"animations": false` (or Settings' switch).
