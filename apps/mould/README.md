# Mould

Environments to switch between: theme, panel, dock, shortcuts, Focus, apps to
open, and what should be installed. Every switch can be undone.

    mould                       the window
    mould list
    mould plan study            what would change
    mould apply study
    mould undo
    mould export study study.mould
    mould inspect file.mould    all it would do
    mould import file.mould

## Format

A mould is a folder with `mould.toml`: `name`, `icon`, `description`,
`packages`, `anvil`, `apps`, `focus`, `features`, `[theme]` (`dark`,
`accent`), `[forge.<section>]` values, `[shortcuts]`, `[[command]]` (`run`,
`why`). A feature is one toml file of the same shape. Shipped ones are in
`data/`; yours are in `~/.local/share/mould/moulds` and
`~/.config/mould/features`. An export is one file, with its features inside
(`[bundled.<id>]`).

## Rules

- forge.toml is written through forge-ipc, as Temper does: comments, order and
  unknown keys stay.
- Before anything changes, the old values are written to
  `~/.local/state/mould/active.json`. Undo puts back only what is still as the
  mould set it; what you changed by hand since stays (lists are merged).
- A mould can set only the keys listed in `core/src/model.rs`: nothing that
  runs a program, names a file or changes the lock screen.
- A mould may not give another job to a key that locks or logs out (by
  default or in your forge.toml), or to the compositor's ways out.
- Commands, and shortcuts that start programs, run only with their own yes,
  every time, shipped or not.
- Mould installs nothing by itself. It shows Anvil's whole plan, asks, and
  Anvil installs only that, asking for the password. Apps it opened and commands it ran are not undone.

## Test

    cargo test --manifest-path core/Cargo.toml
    flutter test
