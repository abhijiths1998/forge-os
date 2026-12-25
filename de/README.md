# ForgeDE

Forge OS's own Wayland desktop. Rust owns everything on the frame path;
Flutter only draws the shell chrome, so a slow widget can never drop a
window frame or lag the mouse.

| Program | What | Language |
|---|---|---|
| `forge-comp` | compositor: windows, title bars, workspaces, snapping, tiling, alt-tab, lock screen, wallpaper, effects | Rust (Smithay) |
| `forge-daemon` | system state: notifications, network, Bluetooth, sound, brightness, battery, power profiles, Forge Thermal, CPU/GPU/RAM stats, media; replaces the Python `forged` (same D-Bus API) | Rust (tokio, zbus) |
| `forge-shell` | panel, launcher, shortcut panel, quick settings, notifications, OSD | Flutter (one engine, two layer surfaces) |
| `forge-de-settings` | settings app; writes `~/.config/forge/forge.toml` | Flutter |
| `forgectl` | everything from the command line | Rust |
| `forge-portal` | xdg-desktop-portal Screenshot/PickColor | Rust |
| `forge-wallpaper`, `forge-palette` | the wallpaper engine (library, set, next/prev, favourites) and colours from the wallpaper; served by forge-daemon, or run by forgectl | Rust |
| `forge-fetch` | the fetch screen (fastfetch presets, logo, theme colours) Forge Terminal shows in new tabs | Rust |

They talk over two Unix sockets (`$XDG_RUNTIME_DIR/forge.sock`,
`forge-daemon.sock`), length-prefixed MessagePack, types in
`crates/forge-ipc`. The Flutter apps reach them through
`crates/forge-bridge` (flutter_rust_bridge v2, package
`packages/forge_bridge`).

## Using it
- Log in: ForgeDE is Forge OS's only session (Hyprland left the ISO on
  30 Nov 2026); SDDM logs into it.
- Nothing to memorise: **Super** opens the launcher; the grid button on the
  panel, **Super+K**, the top-left hot corner, or a right-click on any title
  bar opens the shortcut panel, whose big buttons do everything a key would
  (and show the key).
- Drag a title bar to the left/right edge (half), top (maximise) or a
  corner (quarter). Super+drag moves a window from anywhere.
- Settings: `forge-de-settings`, or quick settings → gear. Everything
  applies at once; `forgectl config print` shows the file.

```sh
forgectl state                 # windows, workspaces, screens
forgectl snap left             # the focused window
forgectl workspace 2
forgectl screenshot ~/shot.png
forgectl wallpaper set ~/Pictures/x.jpg   # next, prev, list, fav, palette
forgectl volume +5 ; forgectl thermal cool ; forgectl system
```

The default wallpaper, Still Water (`session/wallpapers/`), changes with the
time of day: a new picture crossfades in and the accent follows it. Its
pictures come from `branding-source/wallpapers/still_water.py`.

## Building
```sh
just build      # cargo build --release + both Flutter apps
just nested     # comp + daemon + shell in a window on your current desktop
just test       # cargo tests + flutter analyze
just bench      # performance budget (docs/adr/0006-budget.md)
just install    # sudo, into /usr; adds the login-screen session only
```
The ISO builds it as the `forgede` package (`packages/forgede/PKGBUILD`).

## Layout
```
crates/forge-ipc      messages, forge.toml schema, socket codec
crates/forge-comp     compositor
crates/forge-daemon   system services
crates/forge-bridge   Rust side of the Dart bindings
crates/forge-portal   portal backend
crates/forgectl       CLI
crates/forge-fetch    the fetch screen; presets and logo in data/
crates/forge-wallpaper  the wallpaper engine; crates/forge-palette its colours
packages/forge_bridge Dart bindings (generated) + cargokit plugin
shell/  settings/     Flutter apps
session/              login entry, forgede-session, systemd units, PAM, portals
docs/adr/             one record per decision; 0007 lists where this differs from the plan
tools/                nested.sh, bench.sh, install.sh
```

## Status (2026-11-21)
Built and tested nested inside KDE on the RTX 3050: windows, snapping,
tiling, workspaces, lock screen (PAM), alt-tab, panel with live stats,
launcher, quick settings, shortcut panel, settings, portal screenshots.
Memory 242 MB PSS for all three processes, idle CPU 0.7 %.
First real SDDM runs on the dev laptop from 28 Nov 2026; it became the
ISO's only desktop on 30 Nov 2026.
