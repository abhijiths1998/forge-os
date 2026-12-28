# Updates over the air

Asked for by the user on 2026-12-28: "make it ota, add an option for updates in
settings, as easy as possible". Engine: Rekindle* (proposed name), `apps/rekindle`.
The page is "Updates" in Temper. Design: `docs/design/updates`.

## What the user sees

One button. Forge looks for updates once a day, downloads them quietly, and says
"Ready". "Restart and update" does the rest; the computer comes back updated. If it
doesn't start properly, it goes back by itself. "Go back" is on the page for 14 days.
Nothing is installed without the user's yes. Choices: look daily / weekly / only when I ask; download by itself (never on a metered
connection); stable or early versions.

## How

1. **Feed.** Every version is an immutable GitHub Release of the public repository:
   the Forge packages, a pacman database, and `release.json` (version, channel, notes,
   minimum version to update from, every file's size and SHA-256), signed. A small
   signed `channel.json` per channel names the newest version, with a serial number
   and an expiry date.
2. **Trust.** Signatures are made with the user's own key, whose public half is in a
   root-owned file of the `rekindle` package. The download is untrusted until the root part
   has checked it. Refuse: bad signature, an older serial than seen before (replay),
   an expired channel file, a version lower than the installed one, a package not
   listed. Room for a second key, so that a key can be changed.
   HTTPS alone is never enough. No private key in the repository, in tests or in logs.
3. **Forge and Arch together.** Forge's packages are built against Arch's current
   libraries, and Arch doesn't support partial upgrades. So one update is Forge's
   packages plus the system's, in one pacman transaction, worked out and downloaded
   beforehand and checked to resolve. AUR and foreign packages are listed, not touched.
4. **Installing** happens at start-up, outside the desktop, by systemd's offline update
   (`system-update.target`), with a progress screen. A failure there ends in a restart into
   the old system, never in a loop: the trigger link is removed first.
5. **Going back.** Before the first change: a snapper snapshot of the root and a copy of
   `/boot` (kernels are on a separate partition, which the snapshot does not hold; a
   root without its kernel's modules does not start). The home folder is never rolled back.
   After the update a check at login says "good"; without it, the next start offers or
   takes the old system. Without btrfs or snapper: say so before the update, and
   continue only if the user agrees.
6. **Privacy.** The only requests are for the public files. No id, no counts, a
   generic user agent.
7. Power: at least 30 % battery or plugged in. Room: checked for download, snapshot and /boot.

## First step from ForgeDE 1.x

`utils/install-forge-2.sh` stays the way to 2.0, because the old desktop has no
updater. From 2.0 on it is the button.

## What only the user can do

Make the signing key and keep it, and agree to every publication. A release is made
by `utils/release.sh` (builds, tests, signs, shows what goes out, asks, then uploads).
Without them everything is tested against a local server with a throw-away key.
