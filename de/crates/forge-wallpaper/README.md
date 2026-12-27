# forge-wallpaper

Forge's wallpaper engine, used by hearth-daemon (ForgeDE) and by hearthctl
itself when no daemon runs (the Hyprland session). See `src/lib.rs` for
the details.

- **Library**: the Forge wallpapers (`/usr/share/wallpapers/Forge*`, one
  item each; the folder name is its id, dark or light picture by theme),
  `~/Pictures/Wallpapers`, `~/.local/share/forge/wallpapers` and the folders
  in `~/.config/forge/wallpapers.toml` (`folders`, `favourites`).
- **Set**: `~/.local/state/forge/wallpaper` (the one place the choice
  lives), then shown by hearth-comp (ForgeDE) or `forge-wallpaper` (awww).
- **Next/prev**: through the library, or the favourites when two or more
  are marked.
- **Colour from the wallpaper**: with theme.json `accentFromWallpaper`,
  the picture's palette sets `accent`, `tintHue` and the read-only
  `wallpaperPalette` (and `dark`, with `followWallpaperBrightness`); every
  other field is kept, in order. hearth-daemon also applies it when the
  switch is turned on.
- **Thumbnails**: 512 px, `~/.cache/forge/wallpapers/thumb-*.png`, made in
  the background after a listing.

- **Dynamic wallpapers** (Still Water; `forge_ipc::wallpapers`): a Forge
  wallpaper with a picture per time of day in `contents/times/` and an
  `X-Forge` block in metadata.json saying which, with each picture's accent
  (one per mode) and mode. It is one library item. While one of its pictures
  is the chosen wallpaper, `rotate` moves it with the time of day (`[times]`
  or a rotation of your own win). A user who never chose a wallpaper (no
  state file, none in forge.toml) gets Still Water; one with no theme.json
  also starts with the accent and light/dark following it. A picture's
  declared accent wins over the one read from its pixels. Light/dark
  ("follow brightness") moves only when the picture does, so a switch by
  hand holds until then. The pictures are drawn by
  `branding-source/wallpapers/still_water.py`.

- **Online sources** (`src/sources.rs`): Wallhaven (SFW unless you add
  your key and opt in; an Anime filter), NASA APOD (DEMO_KEY without
  yours; video days left out), Unsplash and Pexels (your keys; their
  credit). Searches are cached 10 minutes, calls to a source spaced out,
  requests sent as `ForgeOS-Wallpapers/<version>`, thumbnails fetched here.
  Downloads go to `~/.local/share/forge/wallpapers/<source>-<id>.<ext>`
  with a `.json` credit beside them, up to `download_cap_mb` (2048).
  Keys live in `wallpapers.toml` (mode 600) and are never printed or
  logged (errors have them cut out).

- **Rotation** (`src/rotation.rs`, wallpapers.toml `[rotation]`, `[times]`):
  a source (library, favourites, forge, folder:/path, wallhaven[-anime]:words,
  nasa), shuffle without repeats or in order, an interval (off, 15m, 30m,
  hourly, daily@HH:MM) and a change at login; paused while the screen is
  locked and, optionally, while a window is full screen, a game runs
  (firebrand-daemon's thermal-held-by-game) or do-not-disturb is on. `[times]`
  gives a picture per part of the day (and can switch dark mode). The
  `forge-wallpaper-rotate.timer` user timer (every 15 min, persistent,
  enabled for everyone; it does nothing until a rotation is set) runs
  `hearthctl wallpaper rotate --timer`; ForgeDE's
  `forgede-wallpaper-login.service` and the Hyprland session's
  `forge-wallpaper.service` run `--login`.
- **Quick access** (ForgeDE shell): a Wallpaper tile (tap: next; arrow:
  Patina) and a Colour from wallpaper tile in quick settings; Next
  wallpaper and Favourite wallpaper on the shortcut panel; `wallpaper
  <words>` in the launcher. The Hyprland session's shell has none of these
  yet (`hearthctl wallpaper next` can be bound to a key there).

```
hearthctl wallpaper search <wallhaven|nasa|unsplash|pexels> [words] [--anime] [--page N]
hearthctl wallpaper download <source> <id> [--set]
hearthctl wallpaper rotate [--timer|--login|--now]   rotation [key=value…]
hearthctl wallpaper key [<source> <key|--clear>]   key wallhaven-nsfw on|off
hearthctl wallpaper set <file|id>     next | prev | current
hearthctl wallpaper list [folder] [--json]
hearthctl wallpaper fav [file] [--off]     palette <file>
```

Online, tested 29 Nov 2026: a real Wallhaven anime search (24 results,
~9 s the first time for the thumbnails, 4 ms from the cache), download
with credit, set from Patina; a NASA APOD page; Unsplash without a
key says so; the keys file at 600. Not tried: Unsplash and Pexels with
real keys, Wallhaven beyond SFW, the download cap being reached.

Rotation, tested 29 Nov 2026 (scratch config, no daemon): off by default,
first run sets one, "not due yet" right after, due after an hour, shuffle
doesn't repeat back to back, paused by a game and by do-not-disturb; the
time of day wins; quick-settings tiles shown in nested ForgeDE. Not tried:
the timer across a real reboot, the lock and full-screen pauses, the
launcher's `wallpaper` search (typing into the launcher didn't work with
synthetic keys in nested testing; see the shell), NASA as a rotation source.

Tested: `cargo test -p forge-wallpaper` (library, set, colour on/off with
other fields kept, next/prev wrapping, by id, favourites, thumbnails);
nested ForgeDE: `hearthctl wallpaper set` changes the desktop in ~30 ms and,
with the switch on, the panel, title bars and an open Meniscus take
the new accent within a second; windows stay put. Not tried: the Hyprland
session (awww), and a folder watch (the library is scanned when asked).
