# Crucible (setup) and Touchstone (permissions)

Asked for by the user on 2026-12-28: a strong permission system, and our own
setup in place of Calamares, designed first and then built from the design.
The four `.dc.html` files here are the design. Open one as text: layout, words,
sizes and behaviour are in the markup and its script. The pictures win over this
text for looks; this text wins for safety. The two names are proposals: keep them
in one constant and in packaging, so that a rename is cheap.

## Crucible

Three parts, in `apps/crucible/`:

- **UI** (Flutter on `apps/forge_ui`, runs as the live user, never as root).
- **`crucible-core`** (Rust, `apps/crucible/core`): finds disks, turns choices into
  a *plan*, and checks it. The plan is plain JSON: ordered steps with exact devices.
- **`crucible-run`** (same crate, runs as root): reads one plan on stdin, checks it
  again from scratch, runs it, prints JSON progress lines. It takes no shell strings.

Safety rules, each with a test:

1. Before the last check nothing on any disk changes. Reading is all it does.
2. A disk is named by model + serial + size + partition table hash, not by
   `/dev/sdX`. `crucible-run` compares them right before the first write and stops
   if anything differs.
3. It never offers or touches the stick it started from, read-only disks, or a disk
   with something mounted or in use.
4. The words about what is lost come from the plan itself, never written separately.
5. "Beside Windows": refuse when BitLocker is on, Windows is hibernated or fast
   startup left NTFS dirty, or the shrink check fails; say what to do. Test-shrink
   (`ntfsresize --no-action`) before offering it. Shrink the file system before the
   partition. Reuse the existing EFI partition and never format it.
6. Passwords and the recovery key go over stdin or a pipe, never in arguments,
   files, logs or the plan. LUKS2; argon2id for the password. GRUB can't open that,
   so /boot must stay outside the encrypted part. Say so in the README.
7. Any failure stops, unmounts and closes what it opened, says in plain words which
   state the disk is in, and offers the log. No fake success: the last step mounts the
   result again and checks kernel, initramfs, boot entry, fstab, crypttab and account.
8. Keep what `forge-postinstall.sh` learned (dense kernel copies, presets, live-only
   clean-up, keyring, root lock). Read its comments before changing a line.
9. Works offline, UEFI and BIOS, NVMe, SATA, eMMC and virtio.
10. Calamares leaves the image only after Crucible installs and boots in a VM for:
    whole disk, encrypted, beside Windows, own partitions, BIOS.

Same layout as today: btrfs with @, @home, @cache, @log, @snapshots; EFI partition 1 GiB.

## Touchstone

What can be promised: a program that runs with the user's full account can't be
truly limited. So there are two kinds of app and the UI always says which.

- **Contained**: Flatpaks, website apps, anything opened by Smelter or downloaded, and
  any app the user moves there. Runs under bubblewrap in its own namespaces with a
  Wayland security context, a filtered D-Bus (`xdg-dbus-proxy`), its own home folder,
  no network unless allowed, no devices unless allowed, and a seccomp filter.
- **Full access**: everything else. Shown plainly, never with switches that do nothing.

Parts:

- `de/crates/touchstone`: policy, store, launcher (`touchstone run <app>`), broker, activity log.
- `hearth-comp`: ties each client to its app through the security context, gates screen
  copy, background clipboard, overlays, global keys and synthetic input, and draws the
  "in use" state from what really is in use, not from what an app says.
- `hearth-portal`: camera, microphone, screen, location, files, through the normal
  portals, so existing apps work.
- `hearth-shell`: the question (Prompts) and the dot. Temper: the page (Permissions).
  Smelter: the first-open sheet (NewApp).

Rules, each with a test:

1. Deny is the default and the answer when anything fails: broker gone, store broken,
   unknown app, time-out, screen locked.
2. An app's identity comes from what launched it (security context, cgroup, pidfd),
   never from a name the app gives.
3. The question is drawn by the desktop above everything, can't be covered, clicked or
   typed into by another program (synthetic input is ignored on it), and ignores input
   for the first 500 ms so that a stray key can't allow anything. Enter doesn't allow.
4. An app's own words are shown cut short, cleaned of control and direction characters,
   and marked as the app's.
5. Taking a permission back works at once: streams stop, folders and network go. Where
   something can only end by restarting the app, the UI says so.
6. "Don't allow" is remembered for the day, so an app can't nag.
7. The store and log are 0600, written atomically, not reachable from any box, and hold
   no contents (never what was copied or typed), 30 days at most.
8. Full access for a downloaded app needs the user's password.
9. The lock screen can't be bypassed by any of this, and no question shows over it.
10. No cost when idle: no polling, 0 frames.
