# Crucible: what is carried over, and what others have to change

## forge-postinstall.sh

It is **run as it is**, chrooted into the new system, not ported. So each of
these stays in one place: dense copies of the kernels into `/boot`; plain
mkinitcpio presets without fallback images; removing the archiso and NVIDIA
initramfs settings; the `encrypt` hook and `cryptdevice=`; `mkinitcpio -P`;
the GRUB background; removing root autologin and SSH root login; locking root;
the on-disk pacman keyring; `pacman -Sy`; sudo asking for a password; no SDDM
autologin and Hearth preselected; removing the archiso banner; snapper; the
Forge Mind model.

Its comments about Calamares' own limits (the 15 minutes, the empty `/run`)
need checking by its owner once Calamares goes. Crucible gives it no time limit.

## Calamares' modules

| Module | In Crucible |
| --- | --- |
| partition | the plan: `sfdisk`, `mkfs`, LUKS2 (Calamares made LUKS1) |
| mount | btrfs subvolumes, `compress=zstd:1`, the chroot's `/proc /sys /dev /run /run/udev efivarfs` |
| unpackfs | `rsync -aHAX` without `-S` |
| machineid, locale, localecfg, keyboard, hwclock, networkcfg | `configure()` in `core/src/exec.rs` |
| fstab | written by `fstab()`, with `crypttab` |
| users, removeuser | `account()`; same groups and shell, home `0700` |
| displaymanager | nothing of its own: the script removes autologin and preselects Hearth |
| packages | removes calamares, memtest86+, memtest86+-efi, edk2-shell, crucible |
| shellprocess | runs the script |
| bootloader | `grub-install` with the fallback path, `grub-mkconfig` |
| welcome | 25 GB of disk and 2 GB of memory are needed; no internet needed |

## Deliberately different

- The live user is removed **before** the new user is made, so that the new user
  gets number 1000.
- The new user is **not** put in `nopasswdlogin`. Calamares' `users.conf` adds
  every user to it, which lets the lock screen pass without a password if that
  group is honoured. Whoever owns the profile should decide.
- Passwords need 8 characters. Calamares also asked for two kinds of character,
  but let the person override it.
- No swap partition or file, and no LVM. "Set it up myself" assigns existing
  partitions; GParted makes them.

## Looks

The screens follow `docs/design/crucible` (the older design file only for what
SPEC.md says about safety) and take every colour and type from `forge_ui`, so
they change with theme.json like any app; `lib/` holds no colour of its own (a
test checks it). Under Hearth the glass is the compositor's. Not built from the
design: a screen reader (no orca on the image, so only "Larger text"), "Save the
log to a stick" (it would be another root write to a device), the failed
screen's "What to do" (crucible-run sends no such words), and the unlock screen
at start-up (a boot splash theme).

## What is checked before the first write

Plan rebuilt and compared; password (and signs the unlock screen would type
differently); Secure Boot; the copied system's script, time zone, languages,
keymaps, programs, boot loader, kernel; the live system's tools; a username no
user, group or sysusers line already has; the start-up entries can be read; a
/home to be kept opens; Windows shrinks in a test run; room on a shared EFI
partition; the disk's table is saved in the log; the disk is held open and noted,
and compared again before every write (`sure()` in `core/src/exec.rs`).

What can still only fail after the first write: the tools themselves (a bad or
pulled disk, no memory for argon2id); `rsync` running out of room (25 GB is the
floor; the system's unpacked size is not measured); `ntfsresize` itself;
`locale-gen`, `mkinitcpio`, `pacman` and the postinstall script; the firmware
refusing a new start-up entry (NVRAM full or read-only).

A kept /home is looked at with `noload` / `norecovery` / `nologreplay`, so that
no journal is played back before the first write, and nothing of the live user is
copied to it. Every write is preceded by a check that the disk and every checked
or newly made partition are still where they were (start and size).

After the disk is locked the recovery key is sent to the screens at once, and
the failed screen shows it too. A disk that will not close after the check has
passed is reported as installed, with that said. The log is root's only; the
failed screen reads it with `crucible-run log`.

## Changes needed outside `apps/crucible`

1. `profile/packages.x86_64`: add `crucible`. **Needed before the next ISO
   build**: `apps/build-packages.sh` builds every `apps/*/PKGBUILD` and fails on
   a package the list doesn't name.
2. `profile/packages.x86_64`: check `ntfsprogs`, `rsync`, `efibootmgr` and
   `gparted` stay listed.
3. `apps/build-packages.sh`: check it copies `apps/forge_ui` beside this app as
   it does for the others (it does today), and that nothing drops `core/`.
4. Live session: once every VM case passes, start `crucible` from
   `forge-live-installer` (or point `autostart` in the live `forge.toml` at it).
   The live user's NOPASSWD sudo already covers `sudo -n /usr/bin/crucible-run`.
5. Only then remove Calamares: its package, `etc/calamares`,
   `forge-live-installer`'s `calamares` call.
6. `os-prober` is not in the package list, so today's installs likely get no
   Windows entry in the boot menu. Crucible writes its own entry when it shares
   Windows' EFI partition. A Windows on **another** disk gets none; adding
   `os-prober` (and `GRUB_DISABLE_OS_PROBER=false`) would cover it.

## Nothing real off the live medium

The screens start no restart, partition editor, network page, crucible-core or
crucible-run unless the live image's marks are there (/run/archiso/airootfs and
archisobasedir=forge); only stand-ins run (test/setup_test.dart). crucible-run
asks the same of itself. crucible-core run by hand only reads (udevadm settle,
lsblk).
