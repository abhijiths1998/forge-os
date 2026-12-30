# Rekindle: Forge OS updates over the air

What it must do is in `docs/UPDATES.md`. This is how it is made and tried.

| | |
|---|---|
| `rekindle` | as the user: check, download, apply, back, settings (`--json` for Temper's page) |
| `rekindle-root` | the root part (polkit action `org.forgeos.rekindle`): takes the files on standard input, checks them itself, and installs |
| `rekindle-release` | the maintainer's tool behind `utils/release.sh`; not in the package |
| `feed/` | verifying the signed lists, for Rekindle and the setup app |
| `page/` | Temper's Updates page and the patch that adds it |
| `vm/` | a test machine with real GRUB, btrfs, systemd and pacman |

The scheduled check also reads Arch's published security advisories
(`data/advisories` names the address) and speaks only of problems that an
update here would fix: `docs/UPDATES.md`, "Security fixes".

## The first release

1. Make the key once, outside the repository, and keep a copy somewhere safe:

       cargo run --release --features release --bin rekindle-release -- \
           keygen ~/.config/forge-release/forge.key apps/rekindle/data/keys/forge.pub

2. Commit `apps/rekindle/data/keys/forge.pub`. A second key kept in reserve
   (`forge-spare.pub`, its secret half stored elsewhere) is the only way out if
   the first is lost or stolen.
3. `utils/release.sh 2.0 --notes notes.txt --dry-run`, then without `--dry-run`.
4. The list of updates expires after 60 days: `utils/release.sh --refresh`.

## The login screen

Where `forge-login` is installed and carries `/usr/share/forge-login/for-everyone`
(not yet: it has to be tried on real computers first), the watch service runs `forge-login enable` once
after an update is marked good, so it acts from the start after. `fallback` and
`other` are left alone for good, and `rekindle back` runs `disable` first. To
keep SDDM: `"keep_sddm": true` in the clean-up choices.

## Tests

    cargo test --workspace --lib
    unshare -rm cargo test --features release,test-hooks --test update
    (cd page && flutter test)          # PICTURES=1 writes test/pictures
    vm/build.sh DIR PORT && vm/run.sh DIR PORT

`test-hooks` moves every path under `REKINDLE_ROOT`; it is never in the package.

VM cases are chosen with `SCENARIO` (none: going back; `soname`, `dkms`,
`cleanup`, `repo`, `click`, `screen`, `real`). `real` is a 2.0.2 computer that
takes Rekindle, forge-start and forge-login from the feed, with the power cut
twice in forge-start's hook and twice while the login screen is switched, then
a password at that screen and `rekindle back`; it needs the tag `v2.0.2` and
`HEARTH_COMP=<a built hearth-comp>`.
