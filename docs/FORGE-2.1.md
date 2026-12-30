# Forge OS 2.1: everyday

Decided with the user on 2026-12-30. Foundry is the flagship. Rules for every
agent: `docs/AGENT-RULES.md`. Published like 2.0.2 (`docs/PUBLISHING.md`).

| # | What | Where | Done when |
|---|---|---|---|
| 1 | **Foundry**, the office suite: Typecast, Lattice, Showpiece | `apps/foundry` | 90 % of the list in `apps/foundry/docs/COVERAGE.md` works (70 % on 2026-12-30; slides 55 %), and it is packaged and in Updates |
| 2 | **Start, login and lock** in one look; SDDM goes | design in `docs/design/start`; `profile/.../plymouth`, a new greeter, `de/crates/hearth-comp/src/lock.rs` | see below |
| 3 | Still Valley live wallpaper, with a picker in Settings and a pause in games | branch `live-sky` | merged, packaged; the laptop's hand-made copy removed |
| 4 | Weekly security check: one notice a week, urgent ones at once; a firewall that is on by default | `apps/rekindle`, GitHub job, `de/settings` | Weld (ports 1714-1764) still finds a phone when the user allows it |
| 5 | Faster publishing | `utils/release.sh`, `utils/publish` | several files at once; the live status is in the installed window |
| 6 | Fixes | `de/shell`, `de/crates` | drawing while idle, a screenshot that says OK but writes nothing, `hearthctl screenshot --help` takes a picture |
| 7 | **Start menu, app launcher and search**, three things in place of one | `de/shell/lib/surfaces`, `de/crates/forge-ipc`, design `docs/design/start/Desk.dc.html` | see below |
| 8 | **Four tiers of computer**, found out while installing | `apps/forge-tier` (new), `de/crates/hearth-comp`, `packages/forge-groups`, Calamares and Crucible | see below |

Order: 6 and 2 first, then 7, then 3 and 4, with 1 alongside. If Foundry is not at
90 % when the rest is ready, the user decides: ship it marked early, or wait.

Later: Prospector on Brave (2.2), Crucible (with the next ISO, after its
security review), online wallpapers, accent from the wallpaper, Dynamic Island.

## Start, login and lock

Why: starting up shows pastel petals and the old flame logo, SDDM the same
petals, and the desktop Still Water glass. They look like three systems. An X
server that did not fit the NVIDIA driver also stopped SDDM on 2026-12-29 and
took the first 2.0.1 install with it.

- **Start menu** (GRUB, where the kernels are listed): a theme of its own on the
  same lake, the logo where the splash has it, plain names ("Forge OS", "spare
  kernel") with the version in brackets, "Advanced options" flattened. GRUB
  can't blur, so the glass is drawn beforehand; a row is one line of text; the
  countdown is its timeout bar, laid on the horizon. Names come from a
  grub.d script, so `grub-mkconfig` and `utils/grub-default-kernel.sh` keep
  working, and Rekindle's kernel choice (GRUB_TOP_LEVEL) with them. Without the
  theme, or on a text screen, the plain menu must still start every entry.
  The maker's logo before it belongs to the firmware and is left alone.
- **Boot splash** (Plymouth theme): the lake at night, the Spark-F on a glass
  tile, and the light on the horizon as the progress. Also the disk password
  (missing today) and an update being installed. Plymouth cannot blur: its
  glass is drawn beforehand.
- **Login**: hearth-comp itself as the greeter, on Wayland, started by greetd.
  Same drawing as the lock screen, plus the session and power buttons.
- **Lock**: stays inside hearth-comp, so a crashed shell can't unlock.
- **Checked against the desktop** (2026-12-30, `de/tools/shot.sh`, the user's
  theme): login and lock use the desktop's clock, same size, weight and place,
  so unlocking does not move it; the glass is the theme's; a chosen row is
  white glass, as in the panel. The clock turns dark on a bright wallpaper.
  Login and lock show the user's wallpaper, the menu and the splash the lake.
- The Spark-F takes the flame logo's place everywhere else too, the panel's
  top left corner included.
- **By update**: a package `forge-start` owns the theme files and
  `/etc/default/grub.d/forge-start.cfg` (GRUB reads that folder), so nobody's
  `/etc/default/grub` is edited.

A computer that cannot log in is the worst fault an update can cause:

1. SDDM stays installed and is one command away until 2.2.
2. If the new login fails to come up twice, the next start uses SDDM.
3. Rekindle's "marked good after login" must work with the new login.
4. Tested in a VM: login, wrong password, faillock, autologin, Steam session,
   the start menu with each kernel, two people, two screens, 125 % and 200 %, no GPU, disk password, an update,
   going back. Then on the laptop's NVIDIA card before it is published.
5. A security review of the greeter before release.

## Start menu, app launcher, search

Today the panel's logo, Super and Super+Space all open the search
(`Popup.launcher`). From 2.1:

| Press | Opens |
|---|---|
| the logo, top left | **Start menu**: pinned apps, recent files, places, Settings, Updates, and lock, sleep, restart, shut down |
| Super | **App launcher**: every app on the whole screen, by kind; typing filters |
| Super+Space | **Search**, unchanged |

- The same key or click closes it again, Esc too; only one is open at a time.
- The highlight glides between entries (0.32 s; not with reduced motion).
- Every app shows what it is under its name ("Etch", "Notes").
- Restart and Shut down ask once before they act.
- A right click on an app pins it to the start menu or the dock.
- All of it works by keyboard alone; more apps than fit scroll.
- The top left corner pixel opens the shortcut panel today, which gets in the
  way of the logo: that corner goes off by default, Super+K stays.
- `super_opens_launcher` keeps its meaning: off, Super alone does nothing.
- The panel's logo becomes the Spark-F; Foundry's four icons are redrawn at the
  size of the others.
- An idle desktop still draws 0 frames; the launcher opens within 100 ms.

## Four tiers of computer

The user, 2026-12-30: older laptops without a graphics card count too. The
setup looks at the computer, proposes a tier, and the person can change it
there and later in Temper.

| Tier | Computer | Look | Software |
|---|---|---|---|
| 1 Light | weak | frosted glass | the bare minimum |
| 2 Standard | good processor, no graphics card of its own | frosted glass | everything but Mettle and the AI features |
| 3 Full | good processor and graphics card | liquid glass | everything |
| 4 Monster | far above that | liquid glass at its best | everything, and a monster mode offered during setup |

- Frosted: a blur made once per wallpaper change, no bending of light, no live
  blur of moving windows, short or no animations in tier 1. Plain colour where
  even that is too slow.
- Decided by what the computer can do (memory, cores, a short drawing test),
  not by the name of its chip. A test that fails or cannot run gives the lower
  tier; never a black screen.
- "Without AI": Mettle, Ollama, Striker, Ask in the search and the AI part of
  Etch are neither installed nor shown. Whoever adds them later gets them.
- Monster mode is a proposal until the user has seen it: best glass, live
  wallpaper at full rate, the larger local model, performance profile while
  plugged in. Off unless chosen.
- A computer that is updated to 2.1 keeps its look and its software; it only
  learns its tier and may be offered a change. Nothing is ever removed by it.
