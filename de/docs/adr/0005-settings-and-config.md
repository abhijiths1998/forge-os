# 0005 — forge.toml and forge-de-settings

Date: 2026-11-21 · Status: implemented

- One file, `~/.config/forge/forge.toml` (`FORGE_CONFIG` overrides). Every
  field has a default; unknown keys are ignored; a broken file keeps the
  last good settings (compositor) or shows a banner (settings app).
- `[keybinds]` is a plain table in the file, an ordered list in memory.
- forge-comp watches the directory with inotify (no polling) and applies
  keybinds, input, outputs, workspaces, effects and theme at once.
- Settings app (`de/settings`, binary `forge-de-settings`, so it doesn't
  clash with the Hyprland-era `forge-settings`): Displays, Appearance,
  Windows & workspaces, Shortcuts (records key combos), Keyboard & mouse,
  Panel, Default apps, Network & Bluetooth, Sound, Power & thermals, About.
  Saves 400 ms after the last change, atomically.
