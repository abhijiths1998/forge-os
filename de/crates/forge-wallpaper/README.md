# forge-wallpaper

Forge's wallpaper engine, used by forge-daemon (ForgeDE) and by forgectl
itself when no daemon runs (the Hyprland session). See `src/lib.rs` for
the details.

- **Library**: the Forge wallpapers (`/usr/share/wallpapers/Forge*`, one
  item each; the folder name is its id, dark or light picture by theme),
  `~/Pictures/Wallpapers`, `~/.local/share/forge/wallpapers` and the folders
  in `~/.config/forge/wallpapers.toml` (`folders`, `favourites`).
- **Set**: `~/.local/state/forge/wallpaper` (the one place the choice
  lives), then shown by forge-comp (ForgeDE) or `forge-wallpaper` (awww).
- **Next/prev**: through the library, or the favourites when two or more
  are marked.
- **Colour from the wallpaper**: with theme.json `accentFromWallpaper`,
  the picture's palette sets `accent`, `tintHue` and the read-only
  `wallpaperPalette` (and `dark`, with `followWallpaperBrightness`); every
  other field is kept, in order. forge-daemon also applies it when the
  switch is turned on.
- **Thumbnails**: 512 px, `~/.cache/forge/wallpapers/thumb-*.png`, made in
  the background after a listing.

- **Online sources** (`src/sources.rs`): Wallhaven (SFW unless you add
  your key and opt in; an Anime filter), NASA APOD (DEMO_KEY without
  yours; video days left out), Unsplash and Pexels (your keys; their
  credit). Searches are cached 10 minutes, calls to a source spaced out,
  requests sent as `ForgeOS-Wallpapers/<version>`, thumbnails fetched here.
  Downloads go to `~/.local/share/forge/wallpapers/<source>-<id>.<ext>`
  with a `.json` credit beside them, up to `download_cap_mb` (2048).
  Keys live in `wallpapers.toml` (mode 600) and are never printed or
  logged (errors have them cut out).

```
forgectl wallpaper search <wallhaven|nasa|unsplash|pexels> [words] [--anime] [--page N]
forgectl wallpaper download <source> <id> [--set]
forgectl wallpaper key [<source> <key|--clear>]   key wallhaven-nsfw on|off
forgectl wallpaper set <file|id>     next | prev | current
forgectl wallpaper list [folder] [--json]
forgectl wallpaper fav [file] [--off]     palette <file>
```

Online, tested 29 Nov 2026: a real Wallhaven anime search (24 results,
~9 s the first time for the thumbnails, 4 ms from the cache), download
with credit, set from Forge Themes; a NASA APOD page; Unsplash without a
key says so; the keys file at 600. Not tried: Unsplash and Pexels with
real keys, Wallhaven beyond SFW, the download cap being reached.

Tested: `cargo test -p forge-wallpaper` (library, set, colour on/off with
other fields kept, next/prev wrapping, by id, favourites, thumbnails);
nested ForgeDE: `forgectl wallpaper set` changes the desktop in ~30 ms and,
with the switch on, the panel, title bars and an open Forge Terminal take
the new accent within a second; windows stay put. Not tried: the Hyprland
session (awww), and a folder watch (the library is scanned when asked).
