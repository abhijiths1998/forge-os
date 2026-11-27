# 0001 — Spikes: does it run, and what does Flutter cost?

Date: 2026-11-21 · Status: done

## Compositor on the RTX 3050 (driver 610.57, nvidia-drm.modeset)
The Smithay compositor archived on `archive/forge-desktop` (1 Nov, ran on
this laptop's DRM backend) was ported into `crates/forge-comp` instead of
starting from anvil: ~4.9k lines that already had xdg-shell, layer-shell,
XWayland, server-side title bars, animations, blur and wlr-screencopy. It
builds against smithay 0.7 and runs nested (winit) inside KDE Wayland.

## Flutter layer-shell panel
- One engine, several views: Flutter 3.47's Linux embedder has
  `fl_view_new_for_engine`, so the panel and the overlay share one engine
  (decision below). gtk-layer-shell 0.10 places the GTK windows.
- Measured (nested, NVIDIA, Impeller GL): forge-shell **120–160 MB PSS**
  (dart heap ~17 MB, libflutter ~12 MB, NVIDIA/LLVM driver mappings the
  rest). Under the 250 MB budget.

## Decision
One Flutter process, one engine, two layer surfaces (panel + overlay).
Settings is a separate app (opened rarely; its memory is gone when closed).
