# Step 7: Forge Widgets

The user asked for: "cool widgets which integrates perfectly with our theming
and it should be useful - new app forge widgets".

What exists (de/shell/lib/forge_widgets): placing, dragging, resizing, options,
the board (Super+D), six kinds (big clock, clock, system, thermal, storage,
battery). Improve it; no rewrite, no second widget system.

## Shape

- One shared package, `apps/forge_widget_kit`: the kinds, the card, the small
  drawings, the widgets.json model and an interface for live data. The shell
  gives it real data; the app gives it real data where it can and sample data
  for previews. A widget is drawn by the same code in both.
- `apps/forge-widgets`: the app. Gallery with real, themed previews over the
  current wallpaper; search and sections; sizes S, M, L; add to desktop or
  board; "On your desktop" (options, move between the two, remove); a few
  ready layouts (Clean, Focus, Gaming, Everything useful) with undo; "Edit on
  desktop". App id org.forgeos.widgets, its own icon in the icon set, following
  the accent like the others.
- widgets.json stays the only store. Two writers now (app and shell): re-read
  before writing, write by rename, keep unknown fields and unknown kinds.

## Widgets

| Kind | Does |
|---|---|
| Weather | now, next hours, five days. City typed by the user; nothing is fetched before that. Open-Meteo (no key). At most every 30 min, cached, says how old it is when offline |
| Up next | today's and the next events from Forge Calendar; a tap opens it |
| To-do | add, tick, reorder, clear done; saved as it changes |
| Quick note | a small note, saved as it is typed |
| Focus timer | work and break, start, pause, skip; a notification at the end; survives a shell restart |
| Now playing | cover, title, controls, progress; gone quiet when nothing plays |
| Network | down and up now, a graph, the network's name |
| Devices | battery of the laptop and Bluetooth devices |
| Recently played | the last games of Forge Gaming; a tap starts one |
| World clock | up to four cities |
| Countdown | days to a date, with a name |
| Photo | one picture or a folder, changed on a schedule |

## Rules

- Still Water: glass from the compositor, forge_ui colours and type only, one
  accent, no hard-coded colours, dark and light, readable on every wallpaper
  (4.5:1). Every size laid out on purpose, nothing cut off.
- The wallpaper is the hero, no wall of widgets: the first desktop keeps only
  the big clock. Nothing is added unless the user adds it.
- An idle desktop draws nothing. Clocks and countdowns repaint at the minute.
  Running things (timer, playing, network) at most once a second, only while
  visible, only their own part. Covered or locked: nothing.
- Empty, loading, offline and error states are designed, with one clear next
  step ("Choose a city"), and never a blank card.
- No personal data leaves the machine except the coordinates of the city the
  user typed, to Open-Meteo.
- Keyboard use and screen reader labels in the app.
- At least three rounds of pictures per widget and for the app, compared with
  the still-water references.
