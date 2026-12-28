# Smelter

Double-click a downloaded package: Smelter says what it is and installs it the
right way for Forge OS (Arch based).

    smelter [FILE]                  the window (drop a file on it too)
    smelter --open ID               start an installed app, asking first if new
    smelter inspect FILE [--json]
    smelter list [--json]
    smelter remove ID [--delete-data]

| File | What Smelter does |
|---|---|
| AppImage (type 2) | Copies it to `~/.local/share/smelter/apps`, adds a launcher entry and icon |
| .flatpakref, .flatpak | `flatpak install --user` |
| .pkg.tar.zst | Shows files and install script, installs with pacman through `smelter-root` |
| .deb, .rpm | Offers the Arch or Flathub package first (the AUR when asked); else unpacks a self-contained app under your home, without its scripts, or says why it can't |
| .exe, .msi | A Wine folder of its own per program |
| .apk | `waydroid app install` |
| .dmg, macOS .pkg | Says it can't run here |

Files are told apart by content, not name. Nothing in a file runs before you
press Install. Unpacking has limits (size, file count, ratio, time); paths and
links that leave the package, device files and setuid programs are refused.

**Before the first start** (AppImage, .deb, .rpm). The menu entry of a new app
opens Smelter's question instead of the program: what the file is, where it came
from, whether it is signed, and Contained (the default) or Full access, which
needs your password. Internet, a folder and notifications start switched off.
The answer goes to the Touchstone broker and the entry then runs through
`touchstone run`. No broker or no Touchstone means nothing is started. The
password is sent to the broker only.

- An AppImage is boxed as its one file; an unpacked .deb or .rpm as its whole
  folder. Files it had for /etc or /var are not installed, and libraries in
  Debian's `usr/lib/x86_64-linux-gnu` are not searched; the sheet says so.
  With full access the program runs outside the box, as you, and still finds
  what it expects in /usr and /opt (the system's own files come first).
  Anything in it that asks for the administrator password will not work.
- A contained app has its own home and cannot open your files by path.
- **Windows programs** get a Wine folder each, which is tidiness, not a box:
  they run as you and can reach all your files. **Android apps** run inside
  Waydroid under Android's own permissions. Touchstone controls neither.
- Apps installed by an older Smelter are moved over the next time Smelter runs
  with Touchstone present.
- **Remove** has Touchstone forget the app, so the same file asks again; it
  refuses while the app runs in its box. The files the app saved in its box are
  kept unless you then choose to delete them. If Touchstone does not answer
  (`smelter remove` always: only the window may ask it to forget), the app is
  removed and its permissions stay.

**The reading box.** Every byte of a downloaded file is read by `smelter-cli boxed`
under bubblewrap, started by `smelter-box` (C): no network, a read-only `/usr`,
an empty home, a small private `/tmp`, only that file and no other open
descriptor, a seccomp filter (no keyring, tracing, bpf, io_uring, mounting or
new namespaces), kernel limits on memory, processes, file size and CPU time
(plus a systemd scope where there is a user bus), and a watch on the disk it
fills. The window gets size-capped JSON and checks every field. No bubblewrap,
no reading.

Before an Arch package is installed, Smelter says what it can change (hooks,
sudo, services, setuid and the like, from every file in it, and what it
replaces) and shows its install script whole.

**The root step.** `/usr/lib/smelter/smelter-root` (C) is all that runs as the
administrator, under the polkit action `org.forgeos.smelter.install`. Run as
you (`send`) it opens the package and hands it to pkexec as standard input, so
the password prompt shows only the name and hash. As root it copies it where
only root can touch it, checks the hash of the copy and the package's name,
then runs pacman.

What Smelter added is recorded in `~/.local/share/smelter/manifests`, and
Remove takes out exactly that. Saved files of Windows programs are moved to
`~/.local/share/smelter/kept` unless you ask for them to be deleted. Something
that was already installed before Smelter touched it gets no Remove button.

Not handled: old type 1 AppImages, split Android bundles (.xapk, .apkm),
building AUR packages, checking signatures (pacman checks a `.sig`, as far as its
`LocalFileSigLevel` says).

Layout: `lib/core` (plain Dart: `analyse.dart` runs in the box, `inspect.dart`
and `install.dart` outside, `touchstone.dart` talks to the broker), `helper` (the root step), `lib/ui` (the
window), `bin/smelter_cli.dart`. Tests use made-up packages and stand-ins for
pacman, pkexec, flatpak, wine and waydroid: `flutter test`.
