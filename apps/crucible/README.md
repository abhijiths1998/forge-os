# Crucible

Forge OS's own setup program: it installs the live system onto a disk. It is
meant to replace Calamares, which stays on the ISO until Crucible has passed
every case in the virtual machine (see
`docs/design/setup-permissions/PLAN-crucible.md`).

## Parts

| Part | Runs as | Does |
| --- | --- | --- |
| `crucible` (Flutter, `lib/`) | live user | the screens |
| `crucible-core` (`core/`) | live user | lists disks, makes the plan and its words |
| `crucible-run` (`core/`) | root | checks the plan again, carries it out, checks the result |

The plan goes to `crucible-run` on stdin, the password on the line after it.
`crucible-run` does not trust the plan: it rebuilds it from the choices and
what it sees itself, and refuses if the two differ.

It mounts the new system in a mount namespace of its own, so that no service of
the live system gets a copy of those mounts and keeps the disk busy.

## What it can do

- The whole disk, beside Windows, or partitions you choose.
- UEFI and BIOS.
- btrfs with `@`, `@home`, `@cache`, `@log` and `@snapshots`.
- Disk encryption (LUKS2, argon2id) with a recovery key. The key is typed with
  its dashes.
- The program groups of `packages/forge-groups` (Gaming, Office ...), ticked
  during setup and downloaded into the new system; none is on the stick. Each is
  downloaded first (90 minutes for all together) and only then installed,
  without a time limit. One that can't be had is named at the end and left for
  Welcome; setup finishes without internet too.

**`/boot` stays outside the encryption.** The kernel, the initramfs and the
boot loader's settings can be read, and changed, by someone who has the
computer in their hands. The encryption protects your files on a lost or stolen
computer, not against tampering with one you get back.

**Secure Boot must be off.** Nothing Forge OS starts with is signed. Setup
says so on its first screen and `crucible-run` refuses again before writing.

A locked disk is unlocked before the desktop is there, so a few signs that the
console's keymap types differently are not allowed in the disk password on
German, French, Italian and Swedish keyboards (`AWKWARD_AT_UNLOCK`).

Erasing a partition that is part of a RAID, ZFS, btrfs, LVM or bcache set says
which other disks the set reaches, or is refused when that can't be told.

The screens are in English. The language you choose is the installed system's.
Their looks are `docs/design/crucible`, in the desktop's own theme (theme.json,
followed live); "Connect to Wi-Fi" opens the desktop's network settings.

## Building and testing

```sh
cargo test --release --manifest-path core/Cargo.toml --target-dir build/cargo
flutter test
flutter build linux --release
```

No test touches a real disk. `tests/safety.rs` and `tests/exec.rs` use invented
computers; `tests/images.rs` runs the real partitioning and encryption tools on
plain files. `vm/drive.py erase|enc|beside|own|bios|enc-bios` installs from a
Forge OS ISO inside QEMU onto throwaway disk images and boots the result;
`enc-de` and `enc-fr` also unlock with a German or French keyboard, with and
without the start-up screen, and `secureboot` turns Secure Boot on. `drive.py
ui` boots the live desktop with the built package for `vm/ctl.py` to drive.

`crucible-run` refuses to run unless it is root on a Forge OS live medium. It
has no switch to get round that.

To look at the screens without a live system, point `CRUCIBLE_CORE` and
`CRUCIBLE_RUN` at stand-in programs.

Licence: GPL-3.0-or-later.
