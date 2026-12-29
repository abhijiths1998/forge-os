# Publishing a release (for the publisher)

One click: GitHub builds and tests, this computer checks and signs. The signing
keys never leave this computer. Updating a computer is `docs/UPDATES.md`.

## Once

1. The keys, if there are none: `utils/make-package-key.sh` (commit what it
   writes) and the release key (`apps/rekindle/data/keys/README`). Back up
   `~/.config/forge-release`.
2. `gh auth login`.
3. `utils/publish.sh setup`. It adds "Publish Forge" to the launcher, asks for
   the computer's password, then for both key passwords, and tries them.

## Each release

1. Write `docs/releases/VERSION.txt` ("Title: text" lines), commit, push.
2. Open **Publish Forge**, press **Build on GitHub**, wait (hours at most).
3. Read the list of commits, press **Publish**, enter the computer's password.
   The password dialog names the version and the commit.

Without the window: `utils/publish.sh build VERSION`, `utils/publish.sh status`,
`utils/publish.sh VERSION`. `--channel early` publishes to the early channel.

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
its password, or when the helper's sources change.

## What this does not protect against

- **A commit you did not look at.** Someone who takes over the GitHub account can
  push to the branch. If you pull that and publish, it is signed. The window
  lists the commits since the last release: read them. Author names can be faked.
- The same commit can carry changed scripts in `utils/` that run as you when you
  use them. The installed helper does not change by a pull; do not run `setup`
  again on code you have not read.
- Dependencies (crates, pub packages, Arch's packages of the day) and GitHub's
  runners and signing service are trusted.
- Someone with the account can delete or replace releases, so that updates stop.
  They cannot make computers take anything unsigned.
- Anyone who has this computer's administrator has the keys and passwords.
