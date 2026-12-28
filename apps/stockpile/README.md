# Stockpile

Backups, and clean-up that loses nothing. Forge OS's app, but it needs nothing
else of Forge OS: any Arch Linux with a Wayland desktop will do.

The app is Flutter (`lib/`, on `../forge_ui`); the work is done by
`stockpile-core` (`core/`, Rust), which the app talks to in JSON lines
(`core/src/serve.rs`). `git` must be installed.

## What it does

1. **Choose** the folders to look at and where backups go.
2. **Review** what is there, in four groups.
   - *Git repositories*: commit, push, and delete the local copy. Before a push
     you see the address and tick what goes; a branch or tag the remote never
     had starts unticked.
   - *Junk*: folders their project can make again. They go to the trash.
   - *Steam*: games are left out; saves found on this computer are kept.
   - *Everything else*: a tree to tick.
3. **Back up**, with progress, pause and cancel, and restore from the app.

## Bringing files back

Restore looks for backups on the drives mounted under `/run/media`, `/media`
and `/mnt`, also on a computer that has never run Stockpile. Files go back where
they were. If your home folder has another name now, the old home is mapped to
the new one; the mapping is shown and can be changed. A folder whose drive is
not connected is left out until you say where it goes. Before anything is
written you see what is new, what is already there and what is in the way, and
choose to keep both or to replace (the file replaced goes to the trash).

Projects that were removed with "Only remove here" after being pushed are not in
the backup. Their path, remote and branch are (without passwords), and Restore
offers to clone them again.

## Building

    cargo build --release --locked --manifest-path core/Cargo.toml --target-dir build/cargo
    flutter build linux --release --no-tree-shake-icons
    ./install-local.sh        # into ~/.local, no sudo; --undo removes it

`PKGBUILD` builds the pacman package. Tests:
`cargo test --release --manifest-path core/Cargo.toml --target-dir build/cargo`
(they make throw-away trees under `build/`), and `flutter test`.

## The backup format

A backup is a **restic repository** (format version 2) in
`<drive>/Stockpile/<name>/`, written with the `rustic_core` library
(Apache-2.0 / MIT). Why this and not plain folders: it stores each piece of
data once, across files and versions, compresses it with zstd, checks it by
hash, and keeps names, times, rights, symlinks, hard links and extended
attributes even on exFAT or NTFS. Why not a format of its own: restic's is
documented and other tools read it.

The price: the backup cannot be read in a file manager.

### Restoring without Stockpile

The format insists on a password, so Stockpile uses an **empty** one: there is
none to lose. It also means that anyone who holds the drive can read the
backup. With [restic](https://restic.net) 0.17 or newer:

    restic -r /path/to/Stockpile/NAME --insecure-no-password snapshots
    restic -r /path/to/Stockpile/NAME --insecure-no-password restore latest --target ~/restored --sparse
    restic -r /path/to/Stockpile/NAME --insecure-no-password restore latest --target ~/restored --include /home/me/Documents/report.odt
    restic -r /path/to/Stockpile/NAME --insecure-no-password mount /mnt/backup

`rustic` (`pacman -S rustic`) reads it too:
`rustic -r /path/to/Stockpile/NAME --password "" snapshots`.

### What is added to restic's layout

`.stockpile/` holds the backup's id (so another drive is noticed), a second
copy of the settings file, keys, index and version records (put back by itself
when the first is damaged), and `damaged/` for packs a repair set aside.

### Safety

- Files are opened without following links, and nothing is written into a
  source folder.
- Every file of the repository is written aside, synced, read back, compared
  and only then renamed into place.
- After a run, everything it added is read back, unpacked and compared by
  hash. A version that fails is removed. Old versions are only forgotten after
  that, by the rule you set (by default: keep the newest 5, and everything
  younger than 90 days). A file you deleted lives only in older versions, so it
  is gone when the last of those is forgotten.
- A full or unplugged drive stops the run; earlier versions stay whole, and
  the next run does not send again what already arrived.
- One damaged piece hits only the files that use it; **Check** names them.
  **Repair** sets the damaged packs aside so that the next backup stores those
  files again (older versions lose what else was in those packs).

### "Smallest" and "Faster"

Smallest is zstd level 19, Faster level 3. A file of 1 MB or more whose
samples do not shrink (video, zip, JPEG) is stored as it is. Nothing is ever
re-encoded. Levels 20 to 22 are not offered: a piece is at most a few MB, so
their long windows find nothing more, while each thread's memory grows to
hundreds of MB.

Measured on this project's test machine (at most 5 threads).

zstd on 4.09 MB of source code and documents, 1 MB window, one thread:

| level | bytes | seconds |
|------:|------:|--------:|
| 3 | 1,348,947 | 0.6 |
| 9 | 1,232,839 | 0.4 |
| 15 | 1,203,149 | 5.6 |
| 19 | 1,146,737 | 8.0 |
| 20 | 1,146,737 | 5.8 |
| 22 | 1,146,452 | 3.4 |

The times are single runs on a shared machine and are only rough. The sizes are
what matter: above 19 nothing more is found.

A whole backup through `stockpile-core`:

| files | setting | on the drive | time | peak memory |
|-------|---------|-------------:|-----:|------------:|
| 4.09 MB source and documents | Smallest | 1.51 MB | 5 s | 180 MB |
| 4.09 MB source and documents | Faster | 1.63 MB | 3 s | 154 MB |
| 203 MB base64 of random bytes | Smallest | 152.9 MB | 61 s | 545 MB |
| 203 MB base64 of random bytes | Faster | 152.8 MB | 10 s | 243 MB |

The second kind of data cannot go below about three quarters; on such files
Smallest costs time and gains nothing.

A second version with small changes to 14 MB of files (test
`a_second_version_costs_only_what_changed`) added 94 KB to the 8.7 MB the first
one took.

## What can still be lost

See "Limits" below; the app says the same things where they matter.

## Limits

- **The trash.** What Stockpile removes goes to the trash. Emptying it is final,
  and so is "Delete for good" if you turn it on.
- **A removed repository** takes with it what a remote cannot hold: ignored
  files (listed before you agree), its local git settings and hooks, and commits
  only its reflog remembers. The trash keeps them until it is emptied.
- **Remotes are believed.** A repository is removed when a remote, asked right
  then, has every branch and tag (and there is no stash). What that server does
  afterwards is out of Stockpile's hands. A remote that is a folder on this
  computer counts, and you are told.
- **Old versions are forgotten** by the rule you set, and with them the only copy
  of a file you have since deleted.
- **Files being written** while they are copied may be stored half-done. They are
  named at the end. Databases and virtual machines should be shut down first.
- **Not read, not backed up:** files you may not read are named at the end.
  Sockets and device files are left out.
- **Junk and unticked folders are not in the backup.** Nor are Steam games
  unless you ask.
- **Steam saves** are found by their usual places. A game that keeps progress
  elsewhere is missed, and whether the cloud has a save cannot be told from
  the files.
- **No password:** whoever has the drive can read the backup.
- **One drive is one copy.** Stockpile keeps two copies of the records, not of
  the data: a failing drive can still lose files. **Check** finds that out.
- **Repair** gives up what else was in a damaged pack for the older versions;
  the pack is kept in `.stockpile/damaged`.
- **A run stopped by a full drive** leaves what it had written on the drive. A
  later run does not send it again, but the space is only given back when an old
  version is next forgotten.

Not tried: reading the backup with the real `restic` (it was not installed where
Stockpile was built), a real exFAT or NTFS drive, a real network share, SSH or
HTTPS remotes with real credentials, and any desktop other than Forge's.
