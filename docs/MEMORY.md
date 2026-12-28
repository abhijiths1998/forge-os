# Memory at idle (measured 2026-12-28)

`de/session/measure-idle.sh` repeats everything here (`--help` at the top of
the script). MB. PSS counts shared memory once; swap is what went to zram.

## Answer

The desktop itself is about half a gigabyte. The 4 to 8 GB comes from programs
beside it (games, browser, launchers, the AI gateway, builds, VMs), and part of
what some meters call "used" is kernel cache and driver memory.

Live computer (ForgeDE 1.x), read-only: the desktop's own processes were
shell 151, compositor 65, live wallpaper 55, Xwayland 36 (plus 66 swapped),
udiskie 32, daemon 30, portals and sound about 45, polkit agent 10.

## Hearth 2.0 in the headless rig

Fresh desktop, 25 s idle, 1920x1080, NVIDIA RTX 3050, release builds. PSS +
swap. Three runs of the whole desktop with the session helpers: 531 MB
(526-538): shell 177, Tongs hidden 125, compositor 110, Xwayland 81, daemon 26,
Firebrand daemon and clipboard 12.

Not in the rig: live wallpaper (about 87 with the aurora shader, plus 29 MiB of
video memory), udiskie, polkit agent, portals, PipeWire, system services.
GPU memory in the rig: compositor 118 MiB, shell 150 MiB (video memory, not RAM).

### The shell: trim and Skia apart (three runs each, later build of the shell)

| Runner | MB, mean (runs) |
|---|---|
| as it is (Impeller) | 190 (184, 196, 190) |
| `malloc_trim` 15 s after start | 181 (184, 166, 192) |
| Skia | 155 (147, 160, 158) |
| both | 149 (146, 145, 157) |

Skia gives most of it, but did not pass on frame times, so it is not proposed.
Flutter's FrameTiming, release, three fresh starts each, on a loaded machine
(load about 7). Longest raster time of a first opening, ms, per run:

| First opening | Impeller | Skia |
|---|---|---|
| launcher | 23, 19, 28 | 21, 37, 40 |
| quick settings | 15, 18, 36 | 14, 35, 21 |
| notifications | 11, 24, 13 | 19, 22, 14 |
| shortcut panel | 56, 52, 72 | 26, 66, 226 |

By the tenth opening Skia was as fast or faster. Hearth has no workspace
overview to open. A quiet machine might judge differently.

## Patches (in `de/target/mem-patches/`, not applied)

| Patch | For | Effect | Cost |
|---|---|---|---|
| `shell-runner-memory.patch` | owner of `de/shell` | about 10 MB, within the spread between runs | one `malloc_trim` |
| `panel-idle-frames.patch` | owner of `de/shell` | idle frames from 47 to 17 in 30 s on a busy machine | figures up to 6 s old; under 16 KB/s reads 0K/s |

The Tongs trim patch was withdrawn: 133 MB with it, 133 without (three runs).

## Idle frames

The panel's live figures draw them. hearth-daemon sends statistics every 2 s;
on the rig every one of those changed a shown figure (network speed nearly
every time, processor load often), so the panel repainted, and the embedder
then commits all six views: about 3 compositor frames a time, 45-49 in 30 s.
With `show_system_stats = false` there were 2-3 in 30 s (the clock's minute).

The patch redraws for figures alone at most every 5 s (so every third tick)
and shows network chatter under 16 KB/s as 0K/s. Rig, three runs: 47, 49, 46
frames in 30 s before; 17, 16, 18 after. The shell's tests passed with the
patch on the 20:55 copy of `de/shell` (97; one file could not load there for
lack of a data file). `de/shell` has changed since: the patch still applies,
but was not tested against the newer code. **That is still not 0** on a machine
whose figures move. A quiet machine should get there; only the unit test shows
it, the rig shares this computer's load. A strict 0 means hiding the figures.

## Found, not patched

| What | Gain | Why not |
|---|---|---|
| Start Tongs on first use (drop `forge-tongs.service` from `hearth-session.target`) | about 120 | first Super+V after login took 1.4-2.7 s instead of 0.2-0.6 s (busy machine, 5 tries) |
| Start Xwayland at the first X11 program | about 80 | `hearth-comp` work: smithay starts it at once; listening on the socket first needs its own design |
| Wayland login screen, so sddm's Xorg ends | about 45-60 (RSS) plus helpers | untested; risky on NVIDIA; the image needs a greeter compositor |
| udiskie (Python) started by a udev rule on the first drive | about 32 | cannot be tested without root and a drive |

Tried and not worth a change: `MALLOC_ARENA_MAX=2` (within run-to-run spread);
trimming the live wallpaper (about 3); trimming the daemons (1 to 3).

zswap on top of zram compresses swapped pages twice. Turning zswap off
(`zswap.enabled=0`) saves CPU; no memory saving was measured or is claimed.

The OS image starts nothing large that could simply be deferred: `cups` is
already by socket, Docker is not in the image, Ollama is enabled only when
chosen at install.

## Target for the 2.0 image, right after login

The aim of under 1.2 GB used in all is **not shown to be reachable** on this
laptop. An estimate, not a measurement of a booted image:

| Part | Estimate |
|---|---|
| Desktop processes and session helpers | about 0.6 GB |
| System services and the login screen | up to 0.3 GB |
| Kernel: unreclaimable slab, page tables, vmalloc | about 0.5 GB |
| NVIDIA driver and other pages no counter owns | unknown; 1.2-1.9 GB with today's apps open |

So expect about 1.4 GB plus whatever the driver holds at idle. Lazy Xwayland
and on-demand Tongs would take about 0.2 GB off. To settle it, boot the 2.0
image and run `measure-idle.sh` with nothing opened.

## The user's own programs

Omniroute with its node and esbuild processes (about 450 plus 94 swapped),
browser (about 1500), Minecraft (about 8400 while playing), Steam, VMs and
builds. None of these is part of the desktop.

## What the user can do on this computer today (nothing was done)

| Action | Gain | Loses |
|---|---|---|
| Close Minecraft when not playing | up to about 8 GB | nothing while away |
| Close or trim the browser | about 1.5 GB | open tabs, unless restored |
| Quit Steam when not playing | about 1 GB | quick game start, friends |
| Stop `omniroute.service` | about 450 MB | the AI gateway until started again |
| Disable `docker.service`, enable `docker.socket` | about 100-130 MB | containers no longer start at boot; first command waits |
| Turn the live wallpaper off | about 55 MB and 140 MiB video memory | the moving picture |
| Stop `forge-automount.service` | about 32 MB | USB drives no longer mount by themselves |
| Disable `ollama.service` | about 30 MB idle | local models until started |

## Seen while measuring

- From reading the code: Hearth runs no XDG autostart files, so Daymark's and
  Firesteel's `--background` entries do nothing there, and Daymark reminders
  would not arrive while it is closed. Not tested.
- Under `forge-sandbox/safe`, when everyone's builds pass the 6 GB soft limit,
  every program in it (even `hearthctl config path`) appears to hang.
