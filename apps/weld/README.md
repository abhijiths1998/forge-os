# Weld

The phone link for Forge OS: battery, files both ways, clipboard, ring,
notifications, media, and preset commands. Weld is a window over KDE Connect's
daemon (`kdeconnect`), which does the pairing, the encryption and the network;
the phone runs the ordinary KDE Connect app (Android or iOS).

## Command line

    weld                      open Weld
    weld status [--json]      devices and their state
    weld send FILE…           send files
                              (Forge Files: right-click, Send to phone)
    weld ring                 make the phone ring
    weld clipboard            send the clipboard
      --device NAME|ID        needed when several devices are reachable

`status --json`: `{"daemon":"running|stopped|not-installed","devices":[{id, name,
type, paired, reachable, pairing, battery, charging, notifications}]}`. These
never start the daemon. Exit status: 0 done, 1 couldn't, 2 wrong usage.

## Safe by default

When a device is paired, remote input, running commands, lock and unlock, extra
screen and automatic clipboard sending are turned off until switched on. A
pairing request is only accepted by a click. Received files go to Downloads and
never overwrite (KDE Connect renames them).

## What KDE Connect does that Weld can't change

- A link (or a file sent with "open") from a paired device opens at once. Only
  turning "Files and links" off stops it.
- The clipboard plugin applies what the device sends to this clipboard.
- A device paired from KDE Connect's own notification while Weld is closed has
  its plugins' defaults (all on) until Weld is next opened.
- Uploads have no D-Bus progress: Weld reads how far the daemon has read each
  file from /proc. It says "Sent" only when it saw the end; a small or very fast
  send shows "Passed to KDE Connect". "Failed" means the device or the daemon
  went away; a transfer cancelled on the phone is not reported.

## Building and testing

    flutter analyze && flutter test
    flutter build linux --release
    dart compile exe bin/weld_cli.dart -o build/linux/x64/release/bundle/weld-cli
    WELD_SHOTS=DIR flutter test test/screens_test.dart

`test/support/mock_kdc.dart` mirrors the daemon's D-Bus objects on a private bus.

## Testing against the real daemon

`test/rig/pair.sh PKG DEPS WORK CMD` runs two kdeconnectd in two network
namespaces that reach only each other. PKG is the unpacked `kdeconnect`
package; DEPS holds unpacked libraries it needs that aren't installed
(qt6-connectivity, kpeople, modemmanager-qt, kirigami-addons). Where the
package is installed, PKG is `/` and DEPS an empty `usr/lib` folder. The link is
held to 300 Mbit (`WELD_RIG_RATE`); `WELD_CLI=…/bundle/weld` checks the command
line too.

    dart compile exe test/rig/real_check.dart -o build/real_check
    test/rig/pair.sh PKG DEPS WORK $PWD/build/real_check
