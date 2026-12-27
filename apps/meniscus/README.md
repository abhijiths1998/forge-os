# Meniscus

A liquid glass terminal for Linux, written in C on GTK 4 and VTE. It is the
terminal of [Forge OS](https://github.com/abhijiths1998/forge-os), and runs on
other Wayland desktops too.

- **Glass.** The window sits on the desktop's own glass, with the header, dots
  and type of the other Forge apps, and a pill with the day, the time, the
  folder's git branch and the terminal's size (outside a repository, the size and
  the number of tabs). On other desktops it brings a plain tint; where they
  support it, what is behind the window is blurred.
- **Lit themes.** `reef`, `ember`, `glacier`, `kelp` and `ink`, plus `forge`,
  which follows the desktop's accent. Every text colour stays readable
  (4.5:1 against the glass, 3:1 for bright black). The choice is remembered. Pick one
  with `meniscus theme NAME` or in Forge Themes, under Terminal & Fetch.
- **Tabs and splits**, side by side or stacked. New ones open in the current
  folder. Closing a tab that is still running something asks first.
- **A drop-down terminal.** `meniscus --dropdown` slides one in from the top,
  and hides it again; bind it to a key (Super+` in Forge OS). It needs a
  desktop with layer-shell; elsewhere it is an ordinary window that toggles.
- **A fetch screen** in new tabs: the device's details beside one of five lit
  logos.
- **Search** in the scrollback, Ctrl+click on links, no audible bell. Your
  shell's own files are never changed.

## Using it
```
meniscus [--workdir DIR] [--hold] [-e COMMAND [ARG...]]
meniscus [DIR]
meniscus --dropdown
meniscus theme [reef|ember|glacier|kelp|ink|forge]   change or cycle the light
meniscus fetch [planet|knot|drop|gem|helix|all]      the fetch screen
meniscus chart [numbers... | file]                   bars from numbers or a CSV
meniscus calc EXPRESSION                             a small calculator
meniscus --help | --version
```

| Keys | |
|---|---|
| Ctrl+Shift+T / W | new tab / close tab |
| Ctrl+PgUp / PgDn | previous / next tab |
| Ctrl+Shift+PgUp / PgDn | move the tab left / right |
| Ctrl+Shift+E / O | split side by side / stacked |
| Alt+arrows | move focus between panes |
| Ctrl+Shift+C / V | copy / paste |
| Ctrl+Shift+F | search (Enter next, Shift+Enter previous, Esc closes) |
| Ctrl+plus / minus / 0 | zoom in / out / reset |
| Ctrl+click | open a link |

## Settings
All optional, and read again when they change:
- `~/.config/forge/terminal.json`: `scrollback` (10000 lines) and
  `fetchOnStart` (true: the fetch screen in new tabs).
- `~/.config/forge/theme.json`: `accent` (`#rrggbb`), for the close dot and
  the `forge` theme, and `dark`.
- `~/.config/forge/forge.toml`: `clock_24h`, the panel's clock, for the pill's.

## Building
Needs GTK 4, VTE for GTK 4, gtk4-layer-shell, json-glib and libepoxy, with
meson and ninja to build. On Arch Linux:
```sh
sudo pacman -S --needed base-devel meson gtk4 vte4 gtk4-layer-shell json-glib libepoxy
makepkg -si
```
Elsewhere:
```sh
meson setup build --buildtype=release
meson compile -C build
meson test -C build
sudo meson install -C build
```

The package also installs `forge-terminal`, the command's name until 2.0, as a
link, so older shortcuts keep working.

## Known limits
- No images in the terminal: VTE 0.84 removed its sixel support.
- The terminal font is Martian Mono at a fixed size; use the zoom keys.

## Licence
GPL-3.0-or-later (`LICENSE`). Martian Mono is under the SIL Open Font Licence
(`data/fonts/MartianMono-OFL.txt`).
