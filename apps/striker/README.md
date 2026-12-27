# Striker

Ask in plain words and the desktop changes: "turn on light mode", "make it
quieter", "open my notes and put them on the left". Every change shows what it
was and what it is now, with an Undo.

    striker                      show or hide the panel
    striker "turn on dark mode"  from a terminal
    striker undo                 put back what the last request changed
    striker actions              what it can do
    striker history              this session's changes

In the panel: Enter sends, Ctrl+Z (empty field) undoes, Tab and Shift+Tab reach
the buttons, Esc stops a request and then closes.

## How it works

`core/` (Rust) is the brain, `lib/` (Flutter) the panel; the panel runs
`striker serve` and talks JSON lines with it.

1. Instant rules (`core/src/rules.rs`): common phrasings, typos, "undo that".
2. Only what they can't place goes to the local Ollama model (Forge Mind's,
   `/etc/forge/mind.conf`), loopback only. It can only name actions from the
   list in `core/src/action.rs`; unknown names, out-of-range values and numbers
   or names that weren't in the request make Striker ask back.
3. `core/src/engine.rs` reads the old value, changes it through forge-ipc (the
   accent and "automatic" appearance through theme.json, as Forge Themes does),
   reads it back, and records both.

The model is sent the request and nothing else: no window titles, file names or
file contents. It isn't used while a game runs under GameMode or when there
isn't memory for it; the rules still work.

Closing a window, turning Wi-Fi or Bluetooth off, locking, sleeping and ending
the session ask first. There is nothing that deletes, installs, sends or buys.
Undoing a screenshot moves the file to the trash.

History and timers live in `$XDG_RUNTIME_DIR/striker` and end with the session.

## Limits

- No night light, microphone level, clock-time alarms or scheduled changes.
- The desktop doesn't say where a window is, so Undo after a snap returns it to
  where Striker last put it, or to its free position.
- Closing a window, skipping a track, locking and sleep can't be undone.
- The panel borrows the glass of the `forge-control` layer until forge-comp
  knows `striker`.

## Build and test

    cd core && cargo test && cargo build --release
    cargo run --release --example measure   # the real model, needs free memory
    flutter test && flutter build linux --release
