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
