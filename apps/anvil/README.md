# Anvil

Developer toolchains for Forge OS, from Arch's own repositories.

    anvil                       the window
    anvil list                  the ten sets and what of them is here
    anvil add rust --dry-run    the full list and size, nothing changed
    anvil add go --parts go,lsp
    anvil remove go             only what Anvil added and nothing else needs
    anvil doctor                versions, and what is wrong with PATH
    anvil new python my-thing ~/Projects
    anvil open ~/Projects/thing

`core/` is Rust (all the work, and the command); `lib/` is the window.

## Data

- `data/sets/*.toml`: a set and its parts. Add your own in
  `~/.config/anvil/sets/`; one with a shipped id replaces it.
- `data/tools.toml`: which package has which command.
- `data/templates/<id>/`: `template.toml` and `files/`; `{{name}}` and
  `{{ident}}` are filled in. Yours go in `~/.config/anvil/templates/`.

## Installing and removing

`pkexec pacman -S` or `-R` with the names on the command line. The password
prompt cuts a long command short and never lists dependencies, so the plan is
shown before it; `--expect` then refuses if the plan is no longer that one.
Nothing is fetched outside pacman, and AUR
packages are only named. What was added is kept in
`~/.local/state/anvil/added.json`.

The templates set up a formatter, a test and a `make debug` target in the
terminal; Smithy has no built-in debugger view yet.

## Test

    cargo test --manifest-path core/Cargo.toml
    flutter test
