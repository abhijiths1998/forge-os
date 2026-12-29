# utils

Scripts for working on Forge OS on a real machine: trying changes without an
ISO, and chasing problems (game freezes, heat) on the hardware. Not shipped
in the ISO. Each script's header says exactly what it does; `sudo` ones change
the system.

## Trying changes

| Script | What it does |
|---|---|
| `dev-install-app.sh <app>...` | Builds `apps/<app>` and installs it to `~/.local` (bundle, command, desktop files), restarting it if it was running |
| `sudo install-thermal.sh` | Installs this checkout's `forge-thermal`, its profiles, service, resume hook and polkit action, then re-applies the saved profile |

## Forge OS 2.0 on a machine with an older ForgeDE

| Script | What it does |
|---|---|
| `build-forge-2.sh [package...]` | Builds Hearth and every app as packages from the last commit into `de/target/forge-2/` (no root, nothing installed) |
| `install-forge-2.sh [--with-editors] [--dry-run \| --undo]` | Installs that build: Hearth beside the old desktop, the apps as packages, after a dated backup in `~/forge-2-backups/`; `--undo` puts everything back (app permissions in `~/.local/state/touchstone` are the user's and stay) |

## From that machine to updates over the air (instead of install-forge-2.sh)

| Script | What it does |
|---|---|
| `bridge/make-bridge.sh` | Packs the hand-installed desktop as `forgede` 1.9, the updater and a small Updates window (no root, nothing installed; `bridge/files.txt` says which files) |
| `bridge/install-bridge.sh [--dry-run \| --undo]` | One `sudo pacman -U` of those; the desktop stays as it is. 2.0 then arrives in Updates; the home folder part of `install-forge-2.sh` runs once at the first Hearth login and is put back if you go back |
| `~/.local/share/forge-sandbox/safe utils/bridge/test.sh <2.0 packages>` | The whole way in a virtual machine with this computer's package list: bridge and its undo, update from a local feed with a test key, a power cut while installing, three failed starts and the automatic way back, going back |
| `~/.local/share/forge-sandbox/safe utils/bridge/test-home.sh` | The home folder step alone, about a minute: killed at every command, rebuilt apps, two logins at once, a full disk |

The release this machine updates to: `release.sh 2.0 --min-from 1.9`.

## Games and freezes

| Script | What it does |
|---|---|
| `gaming-check.sh` | Read-only check: kernel, NVIDIA driver and pin, freeze catching, GameMode/MangoHud, power, memory, indexing. Says what to fix |
| `sudo freeze-debug-setup.sh` | Gets ready for the next freeze: `linux-lts` as a second kernel, journal synced every 5 s, SysRq on |
| `freeze-report.sh [-N \| --list]` | After a freeze: how the boot ended, kernel, driver, GPU errors, warnings, the game, the last log lines and temperatures. Saves `~/forge-freeze-<date>.txt` |
| `grub-default-kernel.sh [lts\|zen\|linux]` | Lists kernels, or (with sudo) makes one GRUB's default; refuses one without an NVIDIA module |
| `nvidia-pin.sh [pin\|unpin]` | Holds the NVIDIA driver at its version through `pacman -Syu`, or lets it update |
| `forge-crashlog` + `forge-crashlog.service` | Temperatures, clocks and power to disk every 2 s, so the last readings survive a hard power-off; `forge-crashlog last` shows them |

Installing the crash logger:

    install -m755 utils/forge-crashlog ~/.local/bin/
    install -m644 utils/forge-crashlog.service ~/.config/systemd/user/
    systemctl --user enable --now forge-crashlog

## On a freeze

1. Don't hold the power button. Hold **Alt+PrtSc** and type **R E I S U B**
   slowly: it syncs the disks (the logs of the freeze) and reboots.
2. `utils/freeze-report.sh`, and look at "GPU errors" and the last readings.
