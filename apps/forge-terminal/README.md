# Forge Terminal

Forge OS's terminal: GTK4 and VTE, in C (`src/main.c`, `src/theme.c`).
Version 2 replaced the Flutter terminal of 1.x.

- **Tabs and splits.** Tabs with titles from the program (or its folder);
  splits side by side or stacked, with Alt+arrows to move between panes.
  New tabs and splits open in the current folder (OSC 7). Closing a tab
  that's still running something asks first.
- **Drop-down mode.** `forge-terminal --dropdown` toggles a layer-shell
  terminal that slides in from the top, 60 % of the screen high. It's its
  own application id, so ordinary windows are left alone. Super+` opens it
  in both sessions (Hyprland and ForgeDE).
- **Meniscus look.** `forge-terminal --meniscus` (or its launcher entry
  "Meniscus", or `"look": "meniscus"` in `terminal.json`) opens the liquid
  glass terminal from the Still Water design: two shader passes (flowing
  light + refracted glass), two spring-driven panes that stretch and fuse,
  ripples on typing/Enter/theme switch, Martian Mono 13 px on 1.7, five
  saved themes (`reef`, `ember`, `glacier`, `kelp`, `ink`) plus `forge`
  following the desktop accent, and a no-GL fallback. Companion CLI:
  `meniscus theme|fetch|chart|calc`. The five lit logos render over
  reserved rows and scroll cleanly with VTE; a narrow pane gets a small one,
  and one whose rows were wrapped by a split hides until there is room again.
  The glass grows with the window. It runs as its own application
  (`org.forgeos.meniscus`) with GTK's OpenGL renderer, which keeps 60 frames a
  second at full size. Your zsh dotfiles are never
  modified.
- **The theme, live.** `~/.config/forge/theme.json` is watched: dark/light,
  the accent and `terminalOpacity` restyle open windows at once. Missing
  fields fall back to Forge Glass.
- **Colours from the accent.** The 16 ANSI colours, background and
  foreground are made from the accent (`docs/terminal-palette.md`): red,
  green and yellow keep their meaning, while the background, blue, magenta
  and cyan lean toward the accent's hue, and every colour stays readable
  (4.5:1 against the background, 3:1 for bright black). The zsh prompt and
  Forge Code use the same colours. `"terminalPalette": "classic"` in
  theme.json (or the Theming Kit's Terminal colours switch) brings back the
  fixed navy and light sets.
- **The fetch screen** at the top of each new tab (`forge-fetch`, from
  ForgeDE's `de/crates/forge-fetch`): run on a pipe before the shell starts,
  so it works with any shell and never for non-interactive ones. Not in the
  drop-down, splits or `-e` commands; if forge-fetch is missing, fails or
  takes over 1.5 s, the shell starts anyway.
- **Search** in the scrollback, Ctrl+click on links, no audible bell.
- **Font:** fontconfig's `monospace` when it's a real monospace family,
  else JetBrainsMono Nerd Font; `font` in terminal.json overrides both.

## Usage
```
forge-terminal [--workdir DIR] [--hold] [-e COMMAND [ARG...]]
forge-terminal [DIR]
forge-terminal --dropdown
forge-terminal --help | --version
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

`forge-terminal --help` prints the same as a man-style page.

## Settings
- `~/.config/forge/theme.json`: `dark`, `accent`, `terminalOpacity`,
  `terminalPalette` (`accent` or `classic`), shared with every Forge app;
  the Theming Kit writes it.
- `~/.config/forge/terminal.json` (optional, watched): `fontSize` (11),
  `scrollback` (10000 lines), `font` (a family name), `padding` (10 px
  around the text), `fetchOnStart` (true: the fetch screen in new tabs).

## Images (sixel)
VTE 0.84 removed its sixel support: `vte_terminal_set_enable_sixel` is
kept as an empty function. So images inside Forge Terminal don't work, and
`--version` reports `sixel: no`. The terminal still turns sixel on when a
VTE that has it reports `VTE_FEATURE_FLAG_SIXEL`. Programs that draw
pictures (fastfetch's logo) should use chafa's coloured text blocks here.

## Building
```sh
meson setup build && meson compile -C build && meson test -C build
./build/forge-terminal
```
Needs gtk4, vte4, gtk4-layer-shell and json-glib (plus meson and ninja to
build). `PKGBUILD` builds the same during the ISO build
(`apps/build-packages.sh`), running `meson test` in `check()`. For a quick
try on the dev machine: `utils/dev-install-app.sh forge-terminal`.

## Tested (28 Nov 2026, Arch, VTE 0.84.1)
- `meson test`: theme and settings parsing, the classic palette, the
  accent palette against the shared vectors, and contrast for 24 hues in
  both modes; `makepkg` (build, check, package).
- In nested ForgeDE: changing the accent in theme.json recolours an open
  terminal (indigo, green, red).
- In nested ForgeDE: Super+Return opens it, the glass shows through at the
  theme's opacity, Super+` slides the drop-down in (on its own glass) and
  out again, clear of the bar.
- Not yet tried: tabs, splits and search by hand; the drop-down in the
  Hyprland session; anything on a real ForgeDE login.
