# Forge OS 2.0: the second list (asked for 2026-12-28)

Names marked * are proposals; the user has not confirmed them. Rules for every
agent: `docs/AGENT-RULES.md`. App ids `org.forgeos.<name>`.

| What | Name | Where | Owns |
|---|---|---|---|
| Backup with a UI | Stockpile* | `apps/stockpile` | only that folder |
| Focus mode | Focus | `de/shell`, `de/settings`, `de/crates/hearth-daemon`, `forge-ipc`, `forge-bridge`, `de/packages/forge_bridge` | those |
| Environments you can switch and extend | Mould* | `apps/mould` | only that folder |
| Developer toolchains | Anvil* | `apps/anvil` | only that folder |
| Office suite | Foundry*: Typecast* (documents), Lattice* (sheets), Showpiece* (slides) | `apps/foundry` | only that folder |
| More arcade games, controller in all | Cinder | `packages/forge-games`, `apps/cinder` | those |
| Less memory at idle | - | `de/session`, `apps/firebrand-daemon`, reports for the rest | those |

`de/crates/hearth-comp`, `hearth-portal`, `apps/crucible` and `apps/prospector`
belong to other running agents. Shared files (`profile/packages.x86_64`,
`utils/`, `docs/FORGE-2.0.md`, `apps/build-packages.sh`) are the lead's: say in
the report what must go in.

## Between the parts

- Focus is switched by hearth-daemon. Its request is `SetFocus` (on with a
  profile and an optional end time, or off) and its state is in `DaemonState`;
  `hearthctl focus on|off|status` does the same. Mould uses that command and
  works without it.
- A Mould is a folder with one `mould.toml`: name, icon, packages wanted,
  Anvil toolchains, apps to open, forge.toml values to change, focus profile,
  and "features" (small add-ons with their own toml). Moulds can be exported to
  and imported from one file. Imported ones are untrusted: everything they will
  do is shown first, and a command in one runs only after its own yes.
- Nothing installs system packages by itself. What needs the password goes
  through the system's own prompt, with the full list shown before.

## Safety for Stockpile

It works on the user's own files, so nothing is lost without a clear yes:
deleting a repository's local copy is offered only when every branch, tag and
stash is on a remote that was asked again just before, nothing is uncommitted,
and ignored or untracked files were listed. Junk goes to the trash first.
Backups are checked by hash after writing.
