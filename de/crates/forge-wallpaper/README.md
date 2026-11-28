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

```
forgectl wallpaper set <file|id>     next | prev | current
forgectl wallpaper list [folder] [--json]
forgectl wallpaper fav [file] [--off]     palette <file>
```

Tested: `cargo test -p forge-wallpaper` (library, set, colour on/off with
other fields kept, next/prev wrapping, by id, favourites, thumbnails);
nested ForgeDE: `forgectl wallpaper set` changes the desktop in ~30 ms and,
with the switch on, the panel, title bars and an open Forge Terminal take
the new accent within a second; windows stay put. Not tried: the Hyprland
session (awww), and a folder watch (the library is scanned when asked).
