# Publishing a release (for the publisher)

One click: GitHub builds and tests, this computer checks and signs. The signing
keys never leave this computer. Updating a computer is `docs/UPDATES.md`.

## Once

1. The keys, if there are none: `utils/make-package-key.sh` (commit what it
   writes) and the release key (`apps/rekindle/data/keys/README`). Back up
   `~/.config/forge-release`.
2. `gh auth login`.
3. Commit and push, then run `utils/publish.sh setup` in a terminal. It needs
   `rust`, `flutter`, `gh` and a TPM2. It builds the window, adds "Publish Forge"
   to the launcher, then asks, in this order:
   - this computer's password (`sudo`);
   - `Type yes to install it:` after showing a commit, its author and subject.
     The part that runs as root has fetched that commit from GitHub itself and
     checked that a branch has it: compare it with yours. It then builds the
     signing tool from it under a throwaway account (a few minutes);
   - `Password of the release key`;
   - `Password of the package key (gpg)`.

   Nothing in the checkout is used for what root installs, and a setup that
   fails leaves the one before.

## Each release

1. Write `docs/releases/VERSION.txt` ("Title: text" lines), commit, push.
2. Open **Publish Forge** and read the list of commits (since what this computer
   signed last; the first time, since the notes of the release the signed update
   list names). Press **Build and publish** and leave the window open. GitHub
   builds and tests; a message on the desktop says when that is done.
3. Enter the computer's password. The dialog names the version and the commit:
   they have to be the ones you read. It signs, uploads and checks that the
   update list names the new version; nothing else is asked. If the checkout gets
   a new commit in the meantime, nothing is signed.

The password is asked for every time, on purpose: without it, any program running
as you could send an update to every computer.

Files go up four at a time, the largest first. What is already there and
identical is not sent again, so a stopped upload goes on where it was; every
file's size and SHA-256 are compared (fetched back where GitHub gives none)
before the draft is published. The window shows the megabytes done and the
speed. `utils/publish.sh window` builds the window again after a change to it.

Without the window: `utils/publish.sh auto VERSION` does all of it. In steps:
`utils/publish.sh build VERSION`, `utils/publish.sh status`,
`utils/publish.sh VERSION` (which also asks you to type the version before it
uploads). `--channel early` publishes to the early channel.

Who may update straight to a release (`min-from`) is carried over from the
release before; `utils/release.sh --min-from` changes it. Do not raise it past a
version computers are still on: they are offered only the newest release.

`utils/release.sh` still builds and signs here with typed passwords, and is the
only way for `--urgent`, `--bad`, `--min-from`, `--refresh` and `--rebuild`.
After publishing with it, the next one-click release has to be a higher version.

## What is checked before anything is signed

- GitHub's attestation: made by `.github/workflows/release.yml` of this
  repository, from exactly the commit this checkout is at (which is pushed), on
  GitHub's own runner.
- Every file has the checksum the build lists; none is extra or missing.
- The release before is the signed one, the list is not an older one put back,
  and the new version and packages are higher.

The root helper (`/usr/local/lib/forge-publish/helper`) repeats all of it and
builds the database and the lists itself, so another program running as you
cannot have files of its own signed.

## The stored passwords

In `/etc/forge-publish`, encrypted by systemd-creds to this computer's TPM and
host key, readable only by root, with root's copies of the locked keys.
`utils/publish.sh forget` removes them. Run `setup` again after changing a key or
its password, or when the helper's sources change. A release that was signed but
never uploaded blocks nothing: publish the same or a higher version.

## What this does not protect against

- **A commit you did not look at.** Someone who takes over the GitHub account can
  push to the branch. If you pull that and publish, it is signed. The window
  lists the commits since the last release: read them. Author names can be faked.
- **A program already running as you** can change `utils/publish.sh`, or draw a
  terminal that looks like sudo's or setup's and read what you type there. Run
  setup when you trust the session, and compare the commit it shows with GitHub.
- The workflow's one job both builds and attests. The attestation then says, in
  what GitHub signs, that the machine which built was GitHub's own. With two
  jobs it would speak only for the attesting one, and a self-hosted runner added
  by whoever has the account could take the build. The price: a malicious build
  dependency could also attest files of its own for that commit (it could
  already put anything into the packages).
- Bloomery is built against one pinned `pamac` file from Chaotic-AUR
  (`utils/publish/ci-build.sh`); that repository is not added. When the mirror
  drops the file, the build stops and says so.
- The same commit can carry changed scripts in `utils/` that run as you when you
  use them. The installed helper does not change by a pull; do not run `setup`
  again on code you have not read.
- Dependencies (crates, pub packages, Arch's packages of the day) and GitHub's
  runners and signing service are trusted.
- Someone with the account can delete or replace releases, so that updates stop.
  They cannot make computers take anything unsigned.
- Anyone who has this computer's administrator has the keys and passwords.
