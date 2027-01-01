# Forge OS 2.1.1: Crucible, and what 2.1 left over

Thu 31 Dec 2026 to Sat 2 Jan 2027. Crucible was added by the user on 31 Dec.

## 1. Crucible is the installer

Our own setup (`apps/crucible`) takes Calamares' place on the ISO. Computers that
have Forge OS already get nothing new from it: an installer is only on the ISO.
What it carries over is in `docs/design/setup-permissions/PLAN-crucible.md`.

| Step | Done when |
|---|---|
| Final review by someone who did not write it | Nothing open that can lose data or leave a computer that does not start |
| The graphics card: `forge-nvidia` finds it, installs and configures the driver by itself | RTX 2050 stand-in: driver built, held, in the initramfs; entries in the conf files |
| Everything fixed for Calamares on 30 and 31 Dec holds here too | Btrfs with every subvolume in fstab; VMD in the initramfs; passphrase question visible; opens again after closing; the live keyring is open |
| Groups (Gaming, Office ...) chosen in setup, downloaded, never on the ISO | An install without internet still finishes; they can be fetched in Welcome |
| The tier choice | The right one is preselected |
| On the package list, and `forge-live-installer` starts it | "Install Forge OS" in search and the start menu; the name Calamares is nowhere |
| Calamares goes | Only after every run below has passed |

Install runs, each with two starts from fully off: plain, RTX 2050 stand-in,
encrypted, without internet, beside Windows, keeping an old /home, a disk that is too small,
power cut during the install (the next try must work). Then one update from it.

State, 31 Dec 18:15, from the test ISO of GitHub (rc fdf2eae), through the screens:

| Run | Result |
|---|---|
| Whole disk, encrypted, Office ticked | Pass: password and recovery key unlock, Foundry opens, no failed service |
| Beside a stand-in Windows, not encrypted, no internet | Pass: its 8 files unchanged. Windows was last in the menu, behind six entries of GRUB 2.16's own; fixed |
| The first one updated to a trial 2.1.1 (own keys, nothing uploaded) | Pass: one password, one restart, way back in the menu |

Calamares is gone since. An ISO without it has not been built yet: the next one
on GitHub is the proof. Real Windows, VMD, Wi-Fi and a real NVIDIA card can't be
tried here.

**If a run fails on Saturday, the ISO keeps Calamares and Crucible moves a week.**
The update goes out either way. The ISO is built on GitHub (`iso.yml`, needs
FORGE_PREBUILT), and the user is asked before each push.

## Two outputs of one version (the user, 31 Dec)

| Output | For | Made by |
|---|---|---|
| The update | Computers that have Forge OS | `release.yml`, then signed on the publisher's laptop |
| The full ISO | New computers | `iso.yml` with `release: 2.1.1`, from the packages that were published |

"Build and publish" does the first and then starts the second.

## 2. Leftovers of 2.1, over the update

All merged by 31 Dec 16:20 except where it says otherwise; ext4 and the new login
are still open.

- Foundry: Redo after saving a .pptx; table borders and new shapes in the
  theme's colours; faster "Apply to all".
- A .exe without Wine offers to install it, in place of "install the wine package".
- Search finds "Lock".
- No "Package Manager: Updates Available" beside Forge's own Updates.
- An update that does not need a restart does not ask for one.
- `pacman -Q` no longer warns about the `forge-os` database after an update.
- The laptop's own screen comes on when no other screen is left, also when it
  is switched off in Settings.
- Not done: the NVIDIA line in pacman.conf only where there is such a card. It
  does no harm elsewhere and stays as it is.
- `tests/test_install_forge_2.sh` passes.
- Check: updating a computer that was installed on ext4 (the older ISOs).
- The new login for everyone, if it works on the user's laptop and they say yes.

## 3. System sounds (added by the user on 31 Dec)

Our own set, heard and chosen on a page first. Played by hearth-daemon; one
switch and a volume in Settings; nothing sounds in Do Not Disturb but the alarm
and an almost empty battery. If it is not good by Saturday it moves a week.

State, 31 Dec 16:30: the player, its triggers and Settings are merged and tested.
`de/session/sounds` is empty, so nothing sounds, until the user has chosen from
`docs/design/sounds`. By hand on the laptop: a USB device, the charger, the wait
at shut down. Without a sound for now: a screenshot of a part of the screen, and
a restart by the updater.

## 4. Striker and Mettle: a real assistant (added by the user on 1 Jan)

"make this change in 2.1.1": MiniCPM5 15B is the default model, and web search with
SearXNG is built in. Both need the work on branch `striker-models`, which comes along.

| Part | State, 1 Jan 15:45 |
|---|---|
| llama.cpp engine, harness, web search in Striker | Built and reviewed; the engine ran with the real Ajax 9B |
| MiniCPM5 15B is the default in `models.json` | Done. 28 of 30 tasks, one run each; Ajax 24 |
| SearXNG built in (`apps/striker/docs/SEARXNG.md`) | Built (`packages/forge-search`); tried once with the real engines, not yet from an installed package |
| Mettle downloads what `models.json` lists, with llama.cpp from Arch; Striker's window knows such a model (`apps/mettle/docs/COOKBOOK.md`, its first part only) | Next. Without it nobody can get the new default |
| A computer that can't run the default well is offered a smaller one | With the part above |
| A search and an answer with the real model and the real SearXNG, on the user's laptop | Last |

Not in 2.1.1: the new windows after the design, Hugging Face search, explained
failures beyond a sentence. **If a part isn't proven on Saturday, 2.1.1 waits or goes
without section 4; the user decides.**

## 5. Ten slide templates for Showpiece (added by the user on 1 Jan)

"templates are awesome add them as part of 2.1.1". Design:
https://claude.ai/artifact/6wJPmVg3qMWQRm9as2pivj. Aurora, Swiss, Ridgeline,
Blueprint, Overprint, Still Water, Poster, Orbit, Botanica, Ledger: real .pptx
files with masters, layouts, theme colours and native charts, chosen on Foundry's
start screen. Being built on branch `forge-2.1.1/templates`. Done when every slide,
rendered by Foundry's engine, has been compared with the design, and saving and
reopening loses nothing.
