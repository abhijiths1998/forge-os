# ADR 0003: forge-daemon

Status: accepted (first cut)

## Design
One tokio current-thread runtime, zbus 5 for D-Bus, a unix socket speaking
forge-ipc. A `Hub` holds the single `DaemonState`; each module replaces its own
part (`hub.set`), which is a no-op when nothing changed, and a broadcaster
coalesces dirty marks into one `Event::Daemon` per 50 ms. Transient things
(popups, OSD, notification closed) go out as their own events.

Nothing polls faster than once a second. Sources of change:
- NetworkManager, BlueZ, UPower, power-profiles-daemon, MPRIS: D-Bus signals
  (sender match), debounced 100-250 ms, then only that part is re-read.
- Audio: libpulse subscribe events.
- dnd.json, theme.json, `/etc/forge-thermal/current`, the game-hold file: inotify.
- Brightness: EPOLLPRI on the backlight's `actual_brightness` (the kernel
  notifies it), plus a re-read on the stats tick for drivers that do not.
- Stats (CPU, RAM, load, temperatures, GPU): every 2 s only while an IPC client
  is subscribed; a 30 s housekeeping tick (temperatures, thermal profile) otherwise.

## Decisions
- Audio uses libpulse-binding (pipewire-pulse), not pipewire-rs. It is
  event-driven, gives volume/mute/ports/descriptions directly and setting volume
  is one call; pipewire-rs would need SPA pod parsing and building for the same
  result. Nothing shells out to wpctl/pactl.
- NVML is dlopen'ed lazily, and only read while the NVIDIA GPU's PCI runtime
  status is not `suspended`, so the panel readout never wakes a hybrid-laptop dGPU
  (or pays the ~5 MB NVML load when nobody watches: the handle is dropped when the
  last subscriber leaves).
- Thermal: `forge-thermal list` once at start (profiles), the saved profile read
  from `/etc/forge-thermal/current`, set with `pkexec forge-thermal apply`, exactly
  as forged did.
- forged compat (`org.forgeos.Forged`) is generated from the same state; `tiling`
  comes from the compositor (`CompState` / `ToggleTiling`) and is only refreshed when
  something else changes. Flags: `--replace`, `--no-notifications`,
  `--no-forged-compat`, plus `--forged-name` / `--notifications-name` for tests.
  A name another process owns is a warning, not an error.
- Theme sync (`forge-theme-sync` two seconds after theme.json changes) runs only
  when forged compat is on, i.e. when this daemon replaces forged.
- Logout/Lock go to the compositor socket, falling back to logind. logind's
  PrepareForSleep(true) (with a delay inhibitor) and the session Lock signal send
  `Request::Lock` (the former only if `idle.lock_on_suspend`).

## Not done
- Reconnecting to pulse if the server dies (shown as audio unavailable).
- Notification history is memory-only; expiry is the shell's job
  (`NotificationClosed` reason 1 is never sent by the daemon).
- Mic volume setter (no request for it in forge-ipc; mic mute only).
- Wi-Fi "scanning" busy state; WifiConnect for WPA-Enterprise.
- Bluetooth discovery/pairing.
