# 0002 — forge-comp

Date: 2026-11-21 · Status: implemented, nested-tested; DRM untested since the port

## Shape
`crates/forge-comp/src`: `main` (args, watchdog), `state` (Forge, WinData),
`handlers` (core protocols, commit blockers), `protocols` (presentation,
activation, fractional scale, viewporter, idle-inhibit/notify, pointer
constraints, relative pointer, keyboard-shortcuts-inhibit, foreign toplevel
list, drm-syncobj, data-control, cursor-shape, single-pixel), `lock`
(PAM lock screen), `layout` (workspaces, snapping,
master-stack tiling), `switcher` (alt-tab), `wallpaper`, `idle`, `shadow`,
`settings` (forge.toml hot reload, outputs), `ipc` (forge.sock),
`udev`/`winit` backends, plus the ported `render`, `glass`, `deco`,
`anim`, `grabs`, `capture`, `xwayland`.

## Decisions
- **Redraw only on change.** The archived DRM loop re-armed a timer every
  frame when idle; now a screen draws only when marked dirty (commit, input,
  IPC, animation) and nothing wakes an idle desktop. Measured idle CPU
  0.07–0.25 % nested.
- **Explicit sync**: `linux-drm-syncobj` when the GPU supports syncobj
  eventfds, plus pre-commit blockers (acquire point, else dmabuf fence) so
  no buffer is drawn before the client's GPU work is done.
- **Lock screen drawn by the compositor**, password via PAM (`forge-lock`
  service, else `login`) on a thread. It is the only locker:
  ext-session-lock is not offered (since 2.0), because any client could take
  the lock over and release it without the password. swaylock and hyprlock
  don't work here.
- **Sandboxed apps** (wp-security-context) don't see layer shell, screencopy,
  data control, the window list, virtual keyboard or security context.
- **XWayland: built-in X11 WM kept** (it already ran Steam games on 31 Oct)
  instead of xwayland-satellite (not packaged on Arch here). Revisit if X11
  bugs ever reach the compositor.
- **Wallpaper drawn by the compositor** (cheaper than a full-screen shell
  surface; the blur reads it directly). Live wallpapers stay layer
  surfaces from Forge Wallpapers.
- **Theme**: follows the Forge theme (theme.json, Theming Kit) unless
  `appearance.follow_forge_theme = false`; effects switches apply on top.
- **Outputs** from forge.toml: mode at connect, scale/position live.
- Keybinds come from forge.toml; hardware media/volume/brightness keys go
  to forge-daemon (fallback: wpctl/brightnessctl/playerctl).

## Not done / to verify on hardware
- DRM backend after the port: TTY start, VT switch, hotplug, DPMS (screen
  off uses DrmCompositor::clear / reset_state), direct scanout.
- Tracy zones exist behind `--features profile` (render_screen span, frame
  marks); not yet run.
- VRR, tearing-control, HDR: not in v1.
