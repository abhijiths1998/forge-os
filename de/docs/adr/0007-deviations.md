# 0007 — Where the build differs from the plan, and why

- **Started from the archived compositor**, not a fresh anvil copy: it had
  most of phase 1 and 5 already and had run on this hardware.
- **XWayland**: built-in WM kept; xwayland-satellite isn't packaged here.
- **ScreenCast** comes from xdg-desktop-portal-wlr on forge-comp's
  wlr-screencopy; forge-portal implements Screenshot and PickColor itself.
- **Audio** in forge-daemon uses libpulse-binding (pipewire-pulse) rather
  than pipewire-rs: event-driven, one-call setters; see 0003.
- **Wallpaper** is drawn by the compositor, not a shell layer (memory).
- **Settings binary** is `forge-de-settings` (the Hyprland milestone M7 app
  owns `forge-settings`).
- **One extra request set** in forge-ipc (ChangeVolume/ToggleMute/
  ToggleMicMute/ChangeBrightness) for hardware keys.
