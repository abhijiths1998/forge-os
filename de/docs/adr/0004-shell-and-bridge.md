# 0004 — forge-shell and forge_bridge

Date: 2026-11-21 · Status: implemented, nested-tested

## Bridge
`crates/forge-bridge` (cdylib) + `packages/forge_bridge` (Dart, generated
by flutter_rust_bridge 2.13, built through cargokit as an FFI plugin).
- Streams: `compEvents()`, `daemonEvents()` — a thread per stream,
  reconnecting every second, so the shell survives compositor/daemon
  restarts.
- forge-ipc's enums and config structs are **mirrored**
  (`api/mirror.rs`, `api/config_mirror.rs`): frb translates another crate's
  structs but leaves its enums opaque, and config fields must be mutable
  for settings. The mirrors are generated from forge-ipc and the generated
  code stops compiling if they drift.
- Cargokit is patched to build with the distro's cargo when rustup isn't
  installed (Arch's rust package), and to take an absolute crate path
  (Flutter reaches plugins through symlinks).

## Shell
One engine, two views (`linux/runner/my_application.cc`):
- **panel** — Top layer, `forge-bar` namespace (compositor glass), reserves
  its height.
- **overlay** — Overlay layer, launcher / shortcut panel / quick settings /
  notifications / power menu / OSD / toasts. At rest it is a 1×1
  transparent, click-through surface (never unmapped); open, it covers the
  screen and takes input only where Dart says.

## Lessons (cost real time)
- Widgets that read the singleton state must **not be const**: a const
  widget is never rebuilt, and the panel showed stale data. Lint
  `prefer_const_constructors` is off for this reason.
- Mesa clients need **dmabuf v4 feedback** (main device) or fall back to
  software rendering; the nested backend now advertises it.
- Repaint budget: the daemon ticks stats every 2 s; the shell skips the
  repaint unless what the panel shows changed (CPU ±3 %, RAM ±0.1 G,
  temperature ±2°, or any other state). Idle CPU went 1.85 % → 0.7 %.
