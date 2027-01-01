# Forge OS

*Built hot. Runs cool.*

Forge OS is an Arch-based Linux distro for gaming on Hearth, with
first-class NVIDIA support. It cherry-picks ideas from CachyOS, Nobara,
Garuda, Bazzite and EndeavourOS instead of copying any one of them. See
`docs/ROADMAP.md` for the feature rationale and what's still ahead.

**Forge OS 2.0** is built on Forge's own desktop: Hearth (`de/`), a Rust compositor
and daemon with a Flutter shell; no KDE and, since 30 Nov 2026, no
Hyprland. The plan is in `docs/RELEASES.md`; `docs/HYPRLAND.md` is the
history of the KDE → Hyprland → Hearth (then ForgeDE) move. The version is set in
`forge-os-release` (`forge about` shows it).

## What you get

- **Gaming, ready to go:** Steam, Lutris, Heroic, Wine, Proton tooling
  (ProtonUp-Qt, ntsync), GameMode, MangoHud, vkBasalt, Gamescope and a
  SteamOS-style Big Picture session in the login screen's session list.
- **Drivers for any GPU:** NVIDIA (open kernel modules), plus AMD and Intel
  Vulkan (64- and 32-bit) and hardware video decode, gstreamer codecs, and
  Xbox controllers over Bluetooth (xpadneo).
- **Tuned like Nobara/Bazzite/CachyOS:** linux-zen kernel, zram swap,
  ananicy-cpp with CachyOS's rules, irqbalance, split-lock throttling off,
  per-drive I/O schedulers, power profiles.
- **Quench:** CPU and GPU clock profiles to keep temperatures down,
  from the app or `forge thermal`. The default, Balanced, runs the CPU at
  90% of its maximum.
- **Safe to tinker:** btrfs with snapper snapshots you can boot from GRUB
  (grub-btrfs).
- **Installer:** Crucible, Forge's own, for UEFI and legacy BIOS machines.

## The desktop: Hearth

Forge's own Wayland desktop (`de/`, see `de/README.md`): `hearth-comp` (Rust,
Smithay) draws the windows, their glass title bars, workspaces, snapping,
per-workspace tiling, Alt+Tab, the lock screen and the wallpaper;
`hearth-daemon` (Rust) serves notifications, network, Bluetooth, sound,
battery, power and Quench; the Flutter shell draws the panel, the
launcher, quick settings and the shortcut panel. A calm pastel "liquid
glass" look, Plus Jakarta Sans type, light and dark. Nothing to memorise:
Super opens the app launcher, the logo on the panel the Start menu and
Super+K the shortcut panel, whose buttons do everything a key would. Shortcuts follow Windows and macOS habits: Super+Q
closes, Super+E opens files, Super+L locks, Super+arrows snap, Super+1 to 4
switch workspaces, Alt+Tab switches windows, Super+Space opens the
search, Super+Shift+S takes a screenshot. Tiling is a per-workspace
switch (Super+W), off to begin with. Settings: Temper
(`temper`, Super+I), which writes `~/.config/forge/forge.toml`.
In a terminal:

```sh
forge install obs-studio   # repos, Chaotic-AUR, AUR (via pamac)
forge update               # packages + Flatpaks
forge theme dark           # or light; no argument toggles
forge tile on              # tiling on for this workspace
forge thermal              # temperatures, clocks and the active profile
forge thermal cool         # silent, cool, balanced or performance
```

## Forge apps

In-house apps in the Forge Glass look, in `apps/` (each has a README),
built into the ISO by `apps/build-packages.sh`. The Flutter ones share
`apps/forge_ui`: the theme model, palette and widgets, so they follow the
theme set in the Theming Kit:

| App | Replaces | Built with |
|---|---|---|
| **Firesteel**: Super+Space / Alt+Space command bar for apps, files, Forge actions, power, maths, `> command` and `? web search` | KRunner | Flutter + GTK runner (layer shell) |
| **Bloomery**: Discover, categories, search (repos, Chaotic-AUR, AUR), installed, updates | Pamac GUI | Flutter + libpamac (C++) |
| **Prospector**: tabs (across the top or vertical), bookmarks, history, downloads, built-in ad and tracker blocking (EasyList, EasyPrivacy, Peter Lowe) | Brave as the default | C++ / Qt WebEngine |
| **Hallmark**: screenshots on the Print keys: an area on the frozen screen (loupe, handles), a window (click it) or the whole screen; a thumbnail after; an editor (arrows, boxes, text, highlighter, pixelate, numbered steps, crop); copy, save, copy the text in it. Super+Alt+R records the screen (gpu-screen-recorder, NVENC) | Spectacle | Flutter (forge_ui) + grim |
| **Patina**: themes with their wallpapers (Forge Glass, Frost, Midnight, Ember, Aurora, Mint...), wallpapers (your folders, Forge's, online: Wallhaven, NASA, Unsplash, Pexels; rotation; colour from the wallpaper), live wallpapers (shaders, video), colour and glass sliders, the terminal's fetch screen; `forge theme <name>`, `hearthctl wallpaper` | Appearance and wallpaper settings | Flutter (forge_ui) |

Each is translucent, so hearth-comp's blur frosts it like the rest of the
desktop. Brave stays installed for sites that need Widevine DRM.

## One theme everywhere

A theme set in the Theming Kit (or with `forge theme`, `forge glass`, or the
Control Center's dark switch) is one file, `~/.config/forge/theme.json`, and
reaches as much of the system as can take one:

| Where | How |
|---|---|
| Hearth: blur, the lit edge, corners, shadows | hearth-comp watches theme.json |
| Forge's shell (bar, Control Center, panels) | reads theme.json live |
| Forge apps (Launcher, Store, Files, Terminal...) and Smithy | read theme.json |
| GTK 3 and 4 apps | `forge.css` (libadwaita's named colours, which adw-gtk3 follows), light/dark, icons, fonts, cursor |
| Qt 5 and 6 apps | a Forge Glass palette through qt5ct/qt6ct |
| Firefox, Chromium/Brave, Electron apps, web pages | the appearance portal (light/dark and the accent, from GNOME's settings) |
| Flatpak apps | allowed to read the GTK colours; adw-gtk3 for GTK 3 apps from Flathub |
| The terminal prompt and `forge`'s output | `~/.config/forge/theme.sh`; open terminals follow at their next prompt |
| The login screen | its accent and light/dark (`forge-theme-login`, through polkit) |

`forge-theme-sync` does all of it. forged runs it two seconds after
theme.json changes, from anywhere. `forge theme status` shows where each
place stands, and `forge theme sync` runs it by hand. Not reached: Steam
(its own skin) and apps with their own theme settings (Discord, Brave's own
theme).

## Quench

Caps the CPU's and GPU's maximum clocks at a share of what the hardware
allows, so the machine runs cooler and quieter:

| Profile | CPU | GPU | For |
|---|---|---|---|
| Silent | 60% | 60% | reading, video |
| Cool | 75% | 80% | lower temperatures, most of the speed |
| **Balanced** (default) | 90% | 100% | everyday use |
| Cool gaming | 100% | 100% | games: the firmware holds the CPU at 90 °C / 45 W and the GPU at 80 °C (Lenovo LOQ/Legion only) |
| Performance | 100% | 100% | no limits |
| Custom | 30–100% | 30–100% | your own, set with sliders in the app |

The CPU limit works with amd-pstate, intel_pstate and acpi-cpufreq. On the
GPU it's a clock lock on NVIDIA, a power cap on AMD and a maximum frequency
on Intel. Where the firmware takes limits itself (Lenovo LOQ/Legion, through
`lenovo-wmi-other`), profiles can also set the CPU and GPU temperature limits
and the CPU's sustained and boost watts, which costs less speed than a clock
cap; the app (`apps/quench`) shows the live temperatures, a two-minute
graph, the fan speed and sliders for those limits. The choice is kept across reboots and suspend, and the user at the
machine can switch without a password. Profiles live in
`/etc/forge-thermal/profiles/` and are plain `KEY=value` files.

The artwork is generated: `branding-source/glass/generate.py` (wallpapers,
logo, boot assets; `colors.py` holds the base palette), then `install.sh`
copies them into the profile. See `docs/ROADMAP.md` → "Forge Glass revamp".

## Forge Mind

The local file index and storage analyser that Forge's AI features are
built on (`forge-mind`). It's deterministic: a model only turns a request
into its calls and explains the results, so nothing is guessed and nothing
leaves the machine.

```sh
forge find the pdf from march      # files, from a request in plain words
forge space                        # disk, Steam libraries, snapshots, biggest folders
forge space cleanup                # what could go, with sizes and reasons
forge space clean <path>           # clean one of those (home files go to the trash)
```

Requests are read for the kind of file ("pdf", "screenshots", "videos"), when
("around march", "last week", "2 weeks ago"), where ("in downloads"), how big
("bigger than 2gb") and where it came from ("from github"); the rest are name
words. Rules do this instantly. A local model, run by
[Ollama](https://ollama.com) (qwen3:4b, set in `/etc/forge/mind.conf`, or per
user in `~/.config/forge/mind.conf`), reads longer requests too and adds likely name words: "my landlord's letter"
also looks for lease, rent and tenancy. It only adds words (a small model
guesses dates and file types wrong), takes about a second on a laptop
RTX 3050, and leaves the GPU the moment a game starts (GameMode). Files are
ranked by how many words match, typed words first. The Launcher
(Super+Space) shows these results under the apps.

The ISO carries Ollama (with its Vulkan backend: 40 MB, any GPU, instead of
CUDA's 6 GB) but not the 2.5 GB model. The installer downloads it
(`forge-mind-model`), in the time it can spare; if it's offline or the line
is slow, the first boot with a network finishes the download, resuming
where it stopped. Until then, requests are read by rules alone.

Cleanup knows what fills a gaming Linux disk: Proton prefixes and shader
caches of uninstalled Steam games (across every Steam library), the pacman
cache, AUR build files, node_modules, unused Flatpak runtimes, big files
untouched for a year, and identical files (checked by hash). `clean` only
accepts paths the cleanup list currently names.

The index (SQLite, FTS5) lives in `~/.local/share/forge-mind/` and is
refreshed by a user timer at idle priority; it waits while GameMode is
active. Apps use it over D-Bus (`org.forgeos.Mind`: `Ask`, `Search`,
`Stats`, `Cleanup`, `Clean`, `Index`, all returning JSON), which starts it on
demand; it exits after ten idle minutes.

## Post-install script (faster path, no ISO)

If a full custom ISO is more than you need right now, `post-install/setup.sh`
gives you the same NVIDIA/gaming/optimization cherry-picks as a script you
run on top of a plain Arch install (e.g. straight after `archinstall`):

```sh
./post-install/setup.sh
```

It's an interactive menu (built on [gum](https://github.com/charmbracelet/gum),
which it installs itself) for: NVIDIA driver choice, a gaming-tools
multi-select (Steam, Lutris, Heroic, GameMode, MangoHud, vkBasalt,
ProtonUp-Qt, Gamescope, ...), system optimizations (zram, ananicy-cpp,
irqbalance, reflector, linux-zen), and a default browser. Safe to re-run.

## Building the ISO

**On GitHub** (no disk space needed locally): Actions → **Build ISO** → Run
workflow. It runs the same `build/build.sh build` on GitHub's runner and keeps
the ISO and its checksum as an artifact of the run (14 days by default) for
download from the run's page. See `.github/workflows/iso.yml`.

Arch's own tooling (`mkarchiso`, `pacstrap`) only runs on Arch Linux, so the
build runs inside a Docker container and works from any distro:

```sh
build/build.sh init    # one-time: seed profile/ from upstream archiso releng
build/build.sh build   # produce the ISO into out/
build/build.sh shell   # interactive shell in the build container, for debugging
```

The first `build` run builds the Forge apps and downloads the full desktop
package set, so it's slow. A persistent Docker volume
(`forge-os-pkgcache`) caches downloaded packages across retries. A full build
takes about 40 minutes; the ISO lands in `out/forge-os-<version>-<date>-x86_64.iso`.

## Layout

- `build/` — the Docker build environment (`Containerfile`, `build.sh`).
- `profile/` — the archiso profile: package list, pacman config, and the
  `airootfs/` overlay that becomes both the live session and (via Crucible)
  the installed system.
- `apps/crucible/` — the installer.
- `profile/airootfs/usr/local/bin/` — Forge OS's own tools: `forge`,
  `forge-thermal` (its app is `apps/quench`), and `forge-postinstall.sh`
  (run by the installer).
- `apps/` — Forge OS's in-house apps (see "Forge apps"), each with a
  PKGBUILD; `apps/build-packages.sh` builds every one into the local repo
  during `build/build.sh build`, before mkarchiso.
- `utils/` — scripts for working on a real machine: install an app or
  `forge-thermal` from the checkout, check a gaming setup, catch and report
  hard freezes, switch the default kernel, pin the NVIDIA driver (see
  `utils/README.md`).
- `packages/` — Forge's builds of other packages, built the same way:
  Smithy (Neovim) and Forge's games.
- `branding-source/` — the logo source and the Forge Glass generators.
- `docs/ROADMAP.md` — what's built, what's deferred, and why.

## Testing the ISO

```sh
build/run-qemu.sh live      # boot the newest out/*.iso (UEFI + KVM)
build/run-qemu.sh install   # same, with a 60G test disk attached for setup
build/run-qemu.sh disk      # boot the installed test disk
build/run-qemu.sh reset     # wipe the test disk and its UEFI vars
```

Needs `qemu-full` (or `qemu-desktop`) and `edk2-ovmf`. The test disk lives
in `vm/` (gitignored); `MEM`, `CPUS` and `DISK_SIZE` env vars override the
defaults.

NVIDIA driver behavior, the gamescope session, and secure boot can't be
verified this way — they need real hardware.

## Licence

Forge OS is free software: you can use, study, share and change it under the
GNU General Public License, version 3 or (at your option) any later version. It
comes without any warranty. The full text is in [LICENSE](LICENSE).

Copyright (C) 2026 the Forge OS authors

Some parts are other people's work, or have terms of their own, and keep them.
Wherever a folder or a package names its own licence, that one counts:

- `de/vendor/smithay`: MIT
- `apps/foundry/native/third_party`: LibreOffice's headers, MPL-2.0
- `de/packages/forge_bridge/cargokit`: its own `LICENSE`
- Parts of Striker and `de/crates/forge-models`: from Odysseus, AGPL-3.0-or-later,
  see `CREDITS.md` in each
- `packages/forge-search`: runs SearXNG, AGPL-3.0-or-later, see its `NOTICE`
- App icons: see `de/crates/forge-app-icons/data/CREDITS.md` (CC BY-SA 4.0, CC0, ISC)
  and `branding-source/icons/LICENSE.lucide`
- Fonts: SIL Open Font License, the text is beside them
- Emoji and symbol names in `apps/tongs`: Unicode License
- The games in `packages/forge-games`: no licence chosen yet, see its `CREDITS`

Programs that Forge OS installs from Arch Linux and elsewhere keep their own
licences.
