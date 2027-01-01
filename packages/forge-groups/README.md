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

What is offered is in `/usr/share/forge/models.json` (`default`, and `models`
with `id`, `name`, `does`, `license`, `credit`, `note`, `refusals_removed`
(such a one is never suggested by itself), `repo`, `revision`,
`base`, and `files` with `role` `model` or `adapter`, `path`, `size`,
`sha256`). llama.cpp runs them; no colibri is fetched for them. A file is
`BASE/REPO/resolve/REVISION/PATH`.

Medium and Large, the two colibri models of `/usr/share/forge/assistant.json`,
are offered to nobody any more (a new `install` or `use` is refused). Where
one is installed it keeps working, can be used, checked, moved and removed, an
unfinished download of one can be resumed or cancelled, and an update touches
none of it. (`FORGE_ASSISTANT_OLD=1` lets the tests make such an install.)

- `check --json`: `ram`, `vram`, `active`, `default`, `list` (the ids of
  models.json in order), `choices` by id (`name`, `does`, `license`, `credit`,
  `note`, `untested`, `refusals_removed`, `page`, `offered`, `download`, `space`, `installed`,
  `default_place`), `places` (`dir`, `label`, `free`, `external`, `warning`,
  `fits` and `why` by id). Which model is suggested is not said here: Mettle
  takes that from `forge-models fit`.
- `status --json`: the job (`phase` none, queued, downloading, copying,
  verifying, engine, paused, failed, done, removed; `kind` install, use, move,
  verify; `choice`, `done`, `total`, `rate` bytes a second, `file`, `error`,
  `note`), `assistant` (an id, `medium`, `large`, `none` or null), `installed`
  by id (`name`, `root`, `own`, `bytes`, `external`, `connected`, `missing`)
  and `idle_minutes` (`medium`, `large`, `model`).
- One job at a time, in `forge-assistant.service` (a user unit), so it goes on
  when the window closes and after the next login.
- In `~/.config/forge/mind.conf` it keeps every other line. A listed model is
  `assistant=model` and `model_id`, `model_name`, `model_file`,
  `model_adapter`, `model_context`, `model_cache`, written at once, and only
  after every file is there and checked; the old ones are `assistant=`,
  `medium_model=` and `large_model=`. Starting and stopping a model is
  Striker's (`striker engine`, `apps/striker/docs/COLIBRI.md`).
- Files go to `~/.local/share/forge-assistant/models/ID`, or
  `DRIVE/forge-assistant/ID`. A move copies, checks, and only then removes the
  old files; files the user brought (`use`) are never removed.
- For Medium and Large, colibri is installed by its own installer into
  `~/.local/share/colibri` from a pinned release, unless it is there already;
  then it is left alone, also on remove. It goes with the last of the two.

## The table of all models

`refresh-library` writes `library.json` (`/usr/share/forge/library.json`)
from Hugging Face's API, for whoever makes a release; the result is reviewed
and committed. The script's head says which models get in. A row: `id`,
`name`, `maker`, `repo`, `revision`, `files` (`role`, `path`, `size`,
`sha256`), `params`, `active_params` (read from the "A3B" of a name, where
there is one), `quant`, `context`, `license`, `date` (of the repository) and
`uses` (from the repository's tags).

`forge-models fit --json` adds for each row how it would run here, and a
score from 0 to 100 (`de/crates/forge-models/src/score.rs`, after Odysseus'):
45 % quality (by the number of parameters, less for a smaller quantisation),
30 % estimated speed (40 tokens a second or more is full marks), 15 % how well
it fills the memory, 10 % context (4096 tokens or more is full marks); too big
is 0. No maker or family gets a bonus. Memory for the context and the speed
are estimates.

forge-assistant takes these ids too: the same download, at the pinned
revision, checked by size and SHA-256. `check --json --model ID` asks the
places about one of them.

## Tests

`test/run.sh` (forge-nvidia) and `test/assistant.sh` (forge-assistant): pretend
hardware, pacman, systemd and downloads; nothing is changed.
