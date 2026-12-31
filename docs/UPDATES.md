# Updates over the air

Asked for by the user on 2026-12-28: "make it ota, add an option for updates in
settings, as easy as possible". Engine: Rekindle* (proposed name), `apps/rekindle`.
The page is "Updates" in Temper. Design: `docs/design/updates`.

## What the user sees

One button, "Update". Forge looks for updates once a day and downloads them quietly (Arch's alone once a week, see below).
The click asks for the password once and then does the rest by itself: download, check,
prepare, trial driver builds, a 60 s countdown ("Restart now" / "Later"), restart, install.
The computer comes back updated. If it doesn't start properly, it goes back by itself.
"Go back" is on the page for 14 days.
Nothing is installed without the user's yes. Choices: look daily / weekly / only when I ask; download by itself (never on a metered
connection); stable or early versions.

**"Update", one password.** The click starts `rekindle update`, a process of its own, so
closing the window does not stop it. It asks polkit first, by starting `rekindle-root install`,
which touches nothing until the download arrives on its input, checks it exactly as before,
and then stays for one word about that one prepared update: `restart`, `tonight` or `cancel`.
Its input closes when the run is cancelled or fails, or the person logs out, and it ends. The
countdown does not start while the screen is locked, nobody has touched the computer for two
minutes (ext-idle-notify), or a program blocks shutdown or sleep (`systemd-inhibit`). "Later"
keeps the update prepared; "Install when I shut down" then needs no password as long as the
run is there. Applications alone need no restart and get no countdown.

Answers to a run (restart, cancel, and the yes to updating with no way back) are not protected
against other programs of the same user, which can write them or act as the page does; root
still installs only what it has verified itself, and only after that user's password.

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
5. **Going back.** Before the first change: a snapshot of the root and a copy of `/boot` (kernels are on a
   separate partition, which the snapshot does not hold; a root without its kernel's modules does not start).
   The new system is "good" once somebody has been logged in to the desktop for a moment; without that, the
   third start takes the old one. "Go back" is offered for 14 days. What was on the system disk before going back
   is kept for 14 days too, or until an update needs the room.

   Going back needs both of these:
   - **`/home` on a subvolume or partition of its own.** Going back replaces the whole root, so it must not
     hold the user's files.
   - **GRUB, with `/boot` on a partition of its own.** GRUB is what starts the old system when the new one does
     not start.

   Without either (or without btrfs) Rekindle says so before the update and installs only if the user agrees:
   then there is no snapshot, no automatic way back and no "Go back", and an update that goes wrong has to be
   repaired by hand. If the start-up entry cannot be written at install time, nothing is installed. `/var` and
   `/etc` go back with the system, except where they are subvolumes of their own.
6. **Privacy.** The only requests are for the public files. No id, no counts, a
   generic user agent.
- Drivers built on this computer (dkms): a kernel keeps each one it has. NVIDIA's is also required for the
  kernel the computer was started with and for a new one. A build that fails for a kernel which never had
  that driver stops nothing.
- An NVIDIA driver held by `IgnorePkg` can't be loaded by an X server with another video ABI. When a card runs on
  NVIDIA, `nvidia-utils` stays and the new `xorg-server` has another `X-ABI-VIDEODRV_VERSION` major, Rekindle keeps
  the X server, what is built with it and the drivers naming its ABI back for that update (`pacman --ignore`,
  `IgnorePkg` is not touched), and says so among the held ones. If that does not resolve, Arch's whole part waits.
- A held driver's fixes for newer kernels (in `forge-groups`) are put in place by a pacman hook before dkms builds,
  and the trial build uses the same ones.
7. Power: at least 30 % battery or plugged in. Room: checked for download, snapshot and /boot.

## Security fixes (2.1)

`rekindle` compares the installed packages with Arch's public list
(`security.archlinux.org/issues/all.json`, address in `/usr/share/rekindle/advisories`).

- **Where it is fetched:** by the computer itself, a plain download with nothing about it in it. A GitHub job
  preparing a signed list was not used: GitHub holds no key of ours (the release robot holds none on purpose), and
  such a list would only be a later copy of Arch's.
- **Trust:** Arch does not sign the list. It is read strictly (16 MB at most; names, versions and levels of the
  expected shape, or nothing of it is used) and all it can cause is a notice that opens Updates.
- **What counts:** installed, older than the fixed version, and the fixed version is in the repositories this
  computer updates from. Not counted: held by `IgnorePkg` or by Rekindle, Arch's part waiting, fixed only in
  testing, not fixed at all.
- **When:** fetched once a day (from the 4-hourly timer), so that a critical fix is heard of within a day. A
  notice at most once a week; a critical one at once, once. In a game, Focus or Do Not Disturb nothing is done and
  it is said afterwards. Not on a metered connection; offline it is silent. With "Look for updates: when I ask"
  only the page's "Look now" fetches it.
- **Off:** Temper, Updates, "Security check" (`rekindle settings security off`).

The firewall is `packages/forge-firewall` (see its README).

## [forge-os]: the same packages for pacman (2.0.1)

The package `forge-keyring` trusts Forge's package key and puts this above the first repository of
`/etc/pacman.conf`, so that `pacman -Syu` also updates Forge:

    [forge-os]
    SigLevel = Required DatabaseRequired
    Include = /etc/pacman.d/forge-mirrorlist

- **Its own scriptlet does it**, not the updater: so it comes with the package however that is installed
  (ISO, Rekindle, pacman) and leaves with it. It is added only when pacman's keyring trusts the key; every
  other line stays byte for byte; the first change keeps `/etc/pacman.conf.before-forge`. Comment the
  section out (`#[forge-os]`) to keep it off. Hearth depends on the package.
- **The server is the newest release** (`releases/latest/download`). So every release holds every package of
  its database, unchanged ones byte for byte as before (about 290 MB a release), each with a `.sig`. A release
  is a draft until all of it is there; only stable ones become "Latest". Never publish a release by hand that
  is marked Latest: it would stop `pacman -Sy` on every computer.
- **Rekindle does not depend on it.** It drops the section from its own pacman configuration and trusts its
  minisign signatures as before. After `pacman -Syu` it shows the new version and offers nothing twice; an
  update prepared before that is refused rather than putting older packages back. pacman prints a short note
  that Updates keeps a way back.
- **Once, by the publisher:** `utils/make-package-key.sh`, commit the two files it writes, back up
  `~/.config/forge-release/gnupg`. The key has no expiry. Until then nothing can be published.
- **ISO:** the installer adds the section after it has made the keyring. Publish the first signed release
  before shipping such an image.

## First step from ForgeDE 1.x

`utils/install-forge-2.sh` stays the way to 2.0, because the old desktop has no
updater. From 2.0 on it is the button.

## What only the user can do

Make the signing key and keep it, and agree to every publication. A release is made
by `utils/release.sh` (builds, tests, signs, shows what goes out, asks, then uploads).
Without them everything is tested against a local server with a throw-away key.

## Regular kernel and package updates (user, 2026-12-28)

Two lanes behind the one button:

| Lane | Comes from | Who has to do something |
|---|---|---|
| System: kernel, drivers, security fixes, programs | Arch's own servers, signed by Arch | nobody: it doesn't wait for a Forge release |
| Forge: the desktop and its apps | the signed Forge release | the user approves each release |

- Both go in one transaction. If a new Arch library no longer fits a Forge package, pacman's
  resolution fails: Rekindle then installs nothing, says "waiting for a Forge update", and
  never forces or leaves a package out by itself. The release therefore lists, per package, the
  library names (sonames) its programs load. Before installing, Rekindle checks that each one that is there now
  will still be there. If not, the whole of Arch's part waits (never a partial upgrade) with a sentence naming
  the app and the library, and Forge's part is installed alone if it can be.
- **Holding back.** `channel.json` can carry a signed list of package versions known to be
  bad; Rekindle waits while one of them would be installed. It never removes or
  changes pacman's `IgnorePkg`: this user's machine holds the NVIDIA packages there. Held packages are shown on
  the page. A kernel that a held DKMS driver doesn't build for is not installed: check that
  the module was built for every new kernel before the "good" mark can be given.
- **One kernel** (user, 2026-12-28: "use the latest stable one, I want bleeding edge"): Arch's
  `linux`, no Zen and no LTS spare. So the way back must hold the old kernel too: the copy of `/boot` and the
  snapshot made before every update are what the start menu offers. Kernels a user installed
  themselves are left alone and updated with the rest.
- **Several at once:** five files of a release are downloaded at the same time, the largest first.
- **Quick lane:** a fix marked urgent (signed, in `channel.json`) shows the notice at once
  instead of at the daily look. It is still the user's click.
- **Release robot** (`.github/workflows/`, not written yet): nightly against the day's Arch, build Forge, run the
  tests and an update in a virtual machine, and open an issue when something no longer fits. It holds no key and
  releases nothing.

## A small image: everything else is downloaded at setup

The user does not want all the programs in the ISO. Measured on 2026-12-28 from
Arch's lists (compressed downloads, without Forge's own packages): everything in
`packages.x86_64` 3.7 GB; without games, NVIDIA, editors, AI and Brave about 1.8 GB; a live system that can
start, get online and run the setup about 0.9 GB. The ISO of November is 5.2 GB.

- **On the image:** kernel, firmware, open graphics drivers, Wi-Fi, Hearth's
  minimum, Crucible, and the keys. Aim: about 1 GB plus Forge's own parts.
- **At setup** Crucible installs the newest packages straight into the new disk (pacman into the
  target, the system from Arch and Forge from the signed release), so a new computer
  starts up to date. Needs internet: the setup gets a network page first.
- **The user chooses** groups, each with its size: Everyday (always), Gaming, Developer, Office, AI. NVIDIA is
  picked by the hardware found. Everything can be added later in Bloomery or Settings.
- Downloads are complete and verified before the disk is changed where memory allows; otherwise into the new
  partition, resumable, and a broken connection can be continued.
- Forge's packages must be served as a pacman repository (the feed above): the image no
  longer carries them all.

## Only what changed (user, 2026-12-28)

- **Download:** only packages whose version is newer than the installed one. Nothing that is
  already here, in the installed version or the cache, is fetched again.
- **Forge's packages have versions of their own.** A release lists all of them, but the release tool
  rebuilds and uploads only those whose sources (own folder, shared packages they use, and the libraries they are
  linked to) changed; for the others `release.json` points to the unchanged file of an earlier release, by the
  same SHA-256. One shared version for everything would make every release a full download.
- **System packages:** all that have a newer version go together (Arch supports no partial
  upgrade); the unchanged ones are not touched.
- **Restart only when it is needed.** Needed for: kernel, firmware, drivers, systemd, glibc, the
  compositor, the shell, the daemon and other parts in use by the session. An update of Forge apps alone, whose dependencies
  are all met by what is installed, is applied at once after the click: the app gets its new version
  the next time it is opened. Unsure means restart.
  Rekindle is rebuilt for every version; it is applied like an app only when the computer already has the very
  same sources of it (`since` in `release.json`). A new restart screen or a chosen clean-up still restarts.
- The page says what it is: which parts, how large, and whether a restart is needed. The snapshot is
  made in both cases.

### What fills the ISO of November (4976 MB, looked into on 2026-12-28)

- System (squashfs) 3922 MB; the rest is start-up files: two kernels with an
  initramfs of about 240 MB each, stored twice (once for BIOS, once in the 529 MB EFI partition).
- The initramfs is that large mostly because of NVIDIA firmware (107 of 302 MB unpacked), pulled in by the graphics modules.
- So the small image has two more savings: one kernel instead of two (about 520 MB), and an
  initramfs without the graphics firmware (load it from the system instead; test on NVIDIA and AMD).
  The aim of about 1 GB above did not count the start-up files: expect about 1.2 to 1.5 GB until that is measured.
- Bare Arch, compressed: base 122 MB, with a kernel 274 MB, with all firmware 693 MB.

### Groups and NVIDIA (user, 2026-12-28)

- One list of groups (Gaming, Developer, Office, AI, Brave, Asian fonts), used by Crucible, Welcome
  (Firstheat) and the image: `packages/forge-groups/groups.json`, installed to `/usr/share/forge/`. Nothing in
  it is on the image. Everything can be chosen at setup or later in Welcome, which gets "Everything for games".
- NVIDIA: `forge-nvidia` (`packages/forge-groups/`) finds the card early, before the choices, and Crucible runs it for the new
  system. No card, no driver. It installs the version Forge has tested, all parts
  together, and holds it: today 610.57.04, because 615.78.08 froze this
  laptop in games. The newest kernel and a held driver can stop fitting each other: then the kernel waits.

## A clean-up the person chose (2.0.2)

Nothing happens on a computer without a choices file. Two choices:

    {"newest_kernel": true, "remove": ["linux-zen", "linux-zen-headers", "ollama-cuda", "cuda", "cccl"]}

- **On the page** (from 2.0.2 on). Where `linux` is installed but neither running nor set as the default, "Start with
  the newest kernel"; where any of the five packages is installed, "Remove what isn't needed" with names and sizes.
  Both off. A choice waits in `~/.config/rekindle/chosen.json`, which root never reads, goes along with the next
  download and is taken under that update's password, only if it names nothing outside the set. Then, and only
  then, root's copy is replaced. It can be changed or taken back until the update; with nothing to update, it waits.
  Taking back a choice that is in the home's `choices.json` while root has no copy changes that file at once.
- **Where.** Root's copy is `/var/lib/rekindle/choices.json`. The Rekindle that installs 2.0.2 is the old one and
  cannot pass a choice on, so when root has no copy it also takes `~/.config/rekindle/choices.json` of a member of
  `wheel`: a plain file of that person's, no link anywhere below the home, not writable by others, at most 4 kB, no
  unknown fields. **Another program of the same user could write that file.** What it can ask for is limited by the
  code: that kernel default, and removing only the five packages above. Once root has its copy, homes are not read.
- **Newest kernel** (`95-rekindle-kernel.hook`, after the driver and start-up image hooks, so it works whichever
  Rekindle installs): only if `linux` is installed, its images exist and, where the card is NVIDIA's, it has a
  module. `GRUB_TOP_LEVEL` is set and the new start menu takes the old one's place only if it starts `linux`, still
  lists LTS and still reads `custom.cfg`. Otherwise everything stays and the page says why. Done once: a later
  change by hand stays. "Go back" and the automatic return restore the old default with the rest of the system.
- **Going back cancels the kernel choice** (user's "Go back", or after failed starts; not a power cut or a failure
  while installing): the system gone back to gets a root copy of the choices with `newest_kernel` off, and the page
  says why. Removing stays chosen. The Rekindle that installs 2.0.2 cannot do this: going back from that one
  update, the next update switches the kernel again. To ask for it again, choose it on the page.
- **Packages** (the watch service, only after the new system is marked good and somebody is logged in):
  `ollama-vulkan` replaces `ollama-cuda`; `ollama` and `opencl-nvidia` are marked as wanted; nothing is removed if
  pacman would take anything else along. The running kernel and the last one with the driver stay. Without a
  network or with pacman busy it is tried again at the next start; it never marks the update bad.
- What was done is in `/var/lib/rekindle/cleanup.json` and on the page.

## What is coming, and the weekly rhythm (2.0.2)

- **The offer** is two lines, Forge and System (Arch), each with its number of packages and what is still to
  download (nothing that is in a cache), and one total; "Largest" opens Arch's five largest. One button: all or
  nothing. `rekindle status --json` adds `available.forge_bytes`, `system_bytes`, `largest` (`name`, `bytes`,
  `here`) and, at the top, `choices` (null, or `kernel` and `remove`, each with `chosen`). Older pages ignore them.
- **Forge releases and urgent fixes** (the quick lane) are downloaded and told at once, as before.
- **Arch's updates alone** are downloaded by themselves at most once a week, and told at most once a week (7 days
  less the timer's 4 hours). The same while a Forge release that is already here waits to be installed. So a package
  Arch rebuilds is not fetched again within the week. "Download by itself" off or a metered line: nothing is
  fetched; the weekly notice still comes.
- "Look for updates: daily / weekly / when I ask" still decides how often it looks, and the daily look can find
  that the downloaded set is behind: the page then says what is still missing, and "Update" fetches only that.

## How far it is (2.0.2)


One list of steps with weights (`apps/rekindle/src/progress.rs`), used by the user's side while the update is made
ready and by root at the restart, so both say the same number:

| Step | Weight |
|---|---|
| Download, check | 20, 5 |
| Try the drivers with the new kernel (only with dkms) | 25 |
| Get ready | 5 |
| Install, build drivers (only with dkms), start-up images, finish | 20, 15, 7, 3 |

- The number never goes down and is 100 only when the update is finished, so "ready to restart" is about 55.
  Applications alone have four steps (download, check, install, finish).
- **Driver builds** are followed in `make.log` (dkms sends make's output there, not to its caller): compiled and
  linked files against what the last build of that driver took (`/var/lib/rekindle/builds.json`; else 1500 for
  NVIDIA, 100 for others). Past nine tenths the estimate slows down and never arrives.
- **Page** (`rekindle status --json`: `percent`, `message`, `step`, `steps`, `long`, `elapsed`, `quiet_since`):
  bar, sentence, step x of y, time so far; after two minutes without a change, that it is still working and since
  when. Missing fields (an older rekindle) leave only the bar; an older page ignores the new ones.
- **Restart screen:** `plymouth system-update --progress` and `display-message`. The theme Forge shipped up to 2.0.1
  showed neither. `rekindle-root screen` (`80-rekindle-screen.hook`) replaces that theme where it is unchanged, and
  `usr/lib/initcpio/install/rekindle-screen` makes pacman rebuild the start-up images that hold it. During the
  2.0.2 update itself the old theme and the old Rekindle are running, so the bar appears from the next update on.
- Reporting cannot fail an update: what cannot be read, written or shown is skipped. Root reads only its own files
  and dkms's trees; nothing from the user's side reaches it.
