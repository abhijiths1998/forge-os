# Striker

Ask in plain words and the desktop changes: "turn on light mode", "make it
quieter", "open my notes and put them on the left". Every change shows what it
was and what it is now, with an Undo.

    striker                      show or hide the panel
    striker "turn on dark mode"  from a terminal
    striker undo                 put back what the last request changed
    striker assistant            open the assistant window
    striker engine status        the model in memory (also start, stop, speed)
    striker actions              what it can do
    striker history              this session's changes

In the panel: Enter sends, Ctrl+Z (empty field) undoes, Tab and Shift+Tab reach
the buttons, Esc stops a request and then closes.

## The assistant

A window for conversations with a model on this computer: streamed answers,
stop, answer again, copy, code blocks and tables, conversations kept in
`~/.local/share/striker/chats` (0600) with search, delete and "don't keep this
one", files attached by picking or dropping. The panel's "Continue in the
assistant" carries its conversation over.

Keys: Enter sends (Shift+Enter a new line), Esc stops, Ctrl+N new, Ctrl+F
search, Ctrl+O attach, Ctrl+R answer again, Ctrl+Shift+C copy the answer,
Ctrl+, settings, Del deletes the focused conversation.

The model may ask for the desktop actions (same limits, questions and Undo),
for finding and reading files in folders you allow (none at first; hidden,
private and secret files never), and for the calendar, notes (both asked once)
and system facts, all read-only. There is no shell, writing, deleting,
installing or sending. Once a conversation holds text from a file, a note,
the calendar or a window's title, every desktop action waits for your click,
typed quick commands too.

## Web search

Striker works on this computer. It goes online only when web search is on: off
as it comes. Turn it on in the assistant's settings, or on the card the
assistant shows when a question needs the web. New conversations then start
with it on ("Web on" under the message box turns it off for one), and the
assistant searches by itself when a question needs it. The panel never does.
The words of a search go to the search engines the built-in SearXNG asks
(Google, Wikipedia and others; it runs on this computer, boxed, only while
used), or to your own SearXNG server, to Wikipedia or to Brave Search (with
your key, kept in `~/.config/striker/brave.key`, 0600). In a conversation that has read
private things each search and page waits for a click that shows the exact
words or address; one that has read from the web asks before changes, and
before reading your files, notes or calendar again. Requests are made by curl,
to public https addresses only (your own server may be anywhere; the built-in
one is reached over a socket file), with no cookies and no proxy. The design
and its limits: `docs/WEBSEARCH.md` and `docs/SEARXNG.md`.

## How it works

`core/` (Rust) is the brain, `lib/` (Flutter) the windows; the panel runs
`striker serve`, the assistant `striker chat`, and both talk JSON lines.

1. Instant rules (`core/src/rules.rs`): common phrasings, typos, "undo that".
2. The rest goes to the model: llama.cpp's, as chosen in Mettle, boxed,
   started when first needed and stopped after 10 idle minutes, for a game, or
   by Stop. See `docs/COLIBRI.md`. A Medium or Large model installed before
   keeps working, on colibri; the assistant never switches by itself. An Ollama set up before there was a
   choice keeps working. With no model, a question gets one line saying Mettle
   can set one up.
3. `core/src/engine.rs` reads the old value, changes it through forge-ipc (the
   accent and "automatic" appearance through theme.json, as Patina does),
   reads it back, and records both.

The panel's model is sent the request and nothing else. No model is loaded
while a game runs under GameMode or when there isn't memory for it; the rules
still work.

Closing a window, turning Wi-Fi or Bluetooth off, locking, sleeping and ending
the session ask first. There is nothing that deletes, installs, sends or buys.
Undoing a screenshot moves the file to the trash.

History and timers live in `$XDG_RUNTIME_DIR/striker` and end with the session.

## Limits

- No night light, microphone level, clock-time alarms or scheduled changes.
- The desktop doesn't say where a window is, so Undo after a snap returns it to
  where Striker last put it, or to its free position.
- A plain password written in an allowed text file is read with it: the filter
  leaves out files holding keys and tokens, and secret names.
- colibri takes no penalty settings, so the models' cards are followed only in
  temperature, top-p and top-k.
- Closing a window, skipping a track, locking and sleep can't be undone.

## Build and test

    cd core && cargo test && cargo build --release
    cargo run --release --example measure   # the real model, needs free memory
    flutter test && flutter build linux --release
