# forge-groups

The program groups of Forge OS, and `forge-nvidia`. Used by Crucible (setup),
Welcome (Firstheat) and the image build.

## /usr/share/forge/groups.json

```json
{"groups": [
  {"id": "office", "name": "Office", "description": "One plain line.",
   "packages": {"arch": ["libreoffice-fresh"], "forge": ["foundry"]}}
]}
```

- `id`: `gaming`, `developer`, `office`, `ai`, `brave`, `asian-fonts`.
- `packages`: names by source; any of the four keys may be missing.
  `arch` (core or extra), `multilib`, `chaotic-aur`, `forge` (Forge's own
  repository). To install a group, take all lists together.
- No sizes: ask pacman when showing them, for the packages not yet there:
  `pacman -Sp --needed --print-format %s PKG...`, added up.
- `gaming` names its Vulkan drivers, so that pacman never picks one itself.
  Install the NVIDIA driver before the groups, for the same reason.

## forge-nvidia

```
forge-nvidia detect                the card
forge-nvidia status [--root DIR]   the card and what is installed
forge-nvidia install [--root DIR]  install, hold and check the driver
forge-nvidia fixes [--root DIR]    the fixes for newer kernels, after an update
```

`detect` and `status` print one JSON line and need no password (`status --root`
runs in a chroot and does).

```json
{"found": true, "name": "NVIDIA GeForce RTX 3050 6GB Laptop GPU", "id": "10de:25ec",
 "generation": "Ampere", "supported": true, "laptop": true, "second_gpu": "AMD",
 "tested": "610.57.04-1", "installed": null, "modules": {"6.18.1-arch1-1": false},
 "ready": false}
```

`detect` gives the fields up to `second_gpu` (`"Intel"`, `"AMD"` or null).
Without a card: `found` false, `name`, `id`, `generation` null. `installed` is
the version of `nvidia-utils`, `modules` says per kernel whether the module
is there, `ready` is both.

`install` prints plain lines; the last one is the outcome. Exit codes: 0 done
or no card, 1 failed, 2 wrong usage, 3 card older than Turing (nothing done).
It needs root: run it as `pkexec forge-nvidia install`, or, for a new system
mounted at DIR, `forge-nvidia install --root DIR` as root (uses `arch-chroot`;
the target needs `pacman.conf`, a keyring, synced databases and its kernel).
Run it after the base system and the bootloader's `/etc/default/grub` are in
place. Safe to run again.

It installs `nvidia-open-dkms`, `nvidia-utils`, `nvidia-settings` and, with
multilib, `lib32-nvidia-utils` at the tested version from the Arch Linux
Archive (signatures required), the headers of the installed kernels,
`egl-wayland` and `libva-nvidia-driver`; adds the driver to `IgnorePkg`;
adds `nvidia-drm.modeset=1` to the kernel command line; and checks that the
module was built for every kernel.

The tested version is set at the top of the script; `build/Containerfile`
has the same one.

`nvidia/` holds that version's fixes for newer kernels. On a system that
already has the driver, `69-forge-nvidia.hook` runs `forge-nvidia fixes` after
`forge-groups`, `nvidia-open-dkms` or kernel headers change, before dkms's own
hook: it puts them where dkms looks and, the first time, builds the module for
the kernels that lack it. Updates' trial build uses the same files.

## forge-assistant

The models of the AI assistant, for the person logged in (never root). Mettle
is its window. `forge-assistant` alone lists the commands.

There are three choices: No model (basic commands, nothing downloaded),
Medium and Large. What Medium and Large are is in
`/usr/share/forge/assistant.json` (`models.medium`, `models.large`): `id`,
`name`, `does`, `license`, `credit` (shown where the model is offered),
`base`, `repo`, `revision`, `ram_min_gb`, `ram_good_gb`, `mtp` (has a draft
head), and `files` with `path`, `size`, `sha256`, `optional`. An update that
changes this file changes what is offered.

- `check --json`: `ram`, `vram`, `active`, `suited`, `choices` (`offered`,
  `slow`, `reason`, `download`, `space`, `installed`, `default_place`),
  `places` (`dir`, `label`, `free`, `external`, `warning`, `fits`, `why`).
- `status --json`: the job (`phase` none, queued, downloading, copying,
  verifying, engine, paused, failed, done, removed; `kind` install, use, move,
  verify; `choice`, `done`, `total`, `rate` bytes a second, `file`, `error`,
  `note`), `assistant`, and `installed` by choice (`name`, `root`, `own`,
  `bytes`, `external`, `connected`) and `idle_minutes`.
- One job at a time, in `forge-assistant.service` (a user unit), so it goes on
  when the window closes and after the next login.
- It writes `assistant=`, `medium_model=` and `large_model=` in
  `~/.config/forge/mind.conf` and keeps every other line. Starting and
  stopping a model is Striker's (`striker engine`,
  `apps/striker/docs/COLIBRI.md`).
- Files go to `~/.local/share/forge-assistant/models`, or
  `DRIVE/forge-assistant`. A move copies, checks, and only then removes the
  old files; files the user brought (`use`) are never removed.
- colibri is installed by its own installer into `~/.local/share/colibri`
  from a pinned release, unless it is there already; then it is left alone,
  also on remove.

## Tests

`test/run.sh` (forge-nvidia) and `test/assistant.sh` (forge-assistant): pretend
hardware, pacman, systemd and downloads; nothing is changed.
