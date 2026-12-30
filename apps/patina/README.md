# Patina

The desktop's look in one app (Flutter on `forge_ui`); replaces the Theming
Kit and the Forge Wallpapers stub. `forge-themekit` is a link to it.

| Page | What |
|---|---|
| Themes | built-in and saved themes; a theme can bring a wallpaper ("Keep my wallpaper" stops that); Save as theme stores the current one |
| Wallpapers | the wallpaper engine's library (Forge, your folders, downloads, favourites), folder chips, a preview with the colours the picture would give, Set / Set + colour; keys: arrows, Enter, F, Delete (downloads only), Esc |
| Wallpapers → Online | Wallhaven (Anime filter), NASA, Unsplash, Pexels through the engine: search, more as you scroll, Download then Set, the credit under each; Keys for your API keys |
| Live | a moving wallpaper (forge-livewall): a still picture of each shader as it looks now, on/off, the place for its sun (time zone, or by hand; nothing online), when it pauses, frames a second |
| Colours & Glass | dark/light, accent, colour from wallpaper (and light/dark from it), glass, surfaces, shape |
| Terminal & Fetch | fetch on new tabs, forge-fetch's layout and logo rotation |

```
patina [--page themes|wallpapers|live|colours|motion|fetch]
patina --apply <theme>     # a theme (and its wallpaper), then exit
patina --list
```
The "Wallpapers" launcher entry runs `patina --page wallpapers`.

Everything goes through `~/.config/forge/theme.json` (read by hearth-comp,
Hyprland's theme.lua, the shells, Forge apps, Meniscus, Smithy;
forge-theme-sync takes it to GTK, Qt, the prompt, Flatpak, the login
screen) and `hearthctl wallpaper` (hearth-daemon's engine in Hearth; hearthctl
runs it itself elsewhere). With colour from wallpaper on, the accent in
theme.json is the engine's and the app keeps it when it saves.

Tested (29 Nov 2026, nested Hearth): Wallpapers page lists, previews the
palette, sets by keyboard with the accent following; `--apply` switches
between Forge Glass (its wallpaper) and a saved theme with another.
Not tried: the Hyprland session; saving a theme through the dialog by
hand; picture fit options (not built yet).
