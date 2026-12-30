# Foundry

Forge OS's office suite: **Typecast** (documents, .docx), **Lattice**
(sheets, .xlsx) and **Showpiece** (slides, .pptx). One program, `foundry`,
with a launcher for each.

**The engine is LibreOffice** (libreoffice.org, Mozilla Public License 2.0),
used through LibreOfficeKit, its C interface. It reads, lays out, calculates
and writes the files. The windows, toolbars, dialogs, start screen and look
are Foundry's. Where Foundry has no dialog of its own yet, LibreOffice's is
drawn inside the window, when LibreOfficeKit gives one (see
`docs/COVERAGE.md`).

```
foundry [--text|--sheet|--slides] [--new] [file…]
```

## Parts

- `native/engine/engine.cpp`: `foundry-engine`, one process per open
  document. It renders 512 px tiles, takes keys, mouse and commands, and
  saves, over its stdin and stdout.
- `native/engine/steps*.cpp`: what LibreOfficeKit has no command for, done
  through LibreOffice's UNO API inside the engine (no scripts, no macros).
  `steps_api.cpp` runs a list of calls written by the app's Dart code
  (`Engine.api`), so most features need no new C++.
- `linux/runner/tiles.cc`: the tiles as Flutter textures.
- `lib/engine`, `lib/doc`: the process, its events, saving and recovery.
- `lib/ui`: the windows.

## Fonts

Word's common fonts are drawn with open ones of the same widths, so lines and
pages break as they did: Calibri with Carlito, Cambria with Caladea, Arial,
Times New Roman and Courier New with Liberation Sans, Serif and Mono. The file
keeps the names it had. Calibri Light, Helvetica, Times, Courier and Cambria
Math have stand-ins too (`fonts.conf`, written by the engine for itself), shown
in the font list. A document that asks for a font with no such match gets
one quiet line naming it and what stands in.

If you have a licence for a font, put its files in `~/.local/share/fonts` (your
own font folder) and open Foundry again. `tool/fonts.dart` checks the widths
and page breaks.

## Names and languages

Comments and tracked changes are signed with a name asked for the first time and
changed under File > Your name ("Author" if left empty). The status bar shows the
spelling language and changes it; new documents get the system's, or the nearest
with a dictionary installed.

## Safety

- Each engine runs in bubblewrap: no network, `/usr` read-only, and of the
  user's files only a private copy of the document (and their fonts).
- Macros never run: LibreOfficeKit refuses them unless asked (Foundry does
  not ask), and the profile forbids them too. A locked file's password goes
  to the engine over stdin, never on a command line, and saved and recovery
  copies are locked with it again (PDF, CSV and text cannot be; Foundry
  asks first).
- Nothing outside is fetched: the box has no network at all, and the profile
  blocks linked content besides. `tool/safety.dart` tries a macro document
  and a .docx with a picture on a web server, each with a control that does
  run and does ask.
- Saving writes a new file and moves it into place; the old one stays if
  anything fails. Formats that lose something ask first.
- A copy for recovery is written every 30 s while there are changes, in
  `~/.local/state/foundry/recovery`.

## Build and test

Arch's `libreoffice-fresh` ships `/usr/include/libreoffice/LibreOfficeKit/`
empty, so the headers of the matching release are in
`native/third_party/LibreOfficeKit` (MPL-2.0). Update them when the engine's
major version changes. The UNO headers in `native/third_party/uno/include`
come from the same release's SDK (`uno/generate.sh` says how), and the engine
is linked to the UNO runtime in `/usr/lib/libreoffice/program`.

```
flutter build linux --release
flutter test
FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/safety.dart    # passwords, macros, links
FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/fidelity.dart  # what opening and saving loses
FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/proof.dart     # speed, memory, crash isolation
FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/coverage.dart  # docs/COVERAGE.md
```

## Not yet

Typing through an input method (CJK composition), pictures from the system
clipboard, changing a chart's type or numbers, pivot tables, data validation, a
table of contents, animations beyond entrances, editing the master slides on the page itself (there is
a panel),
and the speaker notes page (notes are written and read; their page cannot be shown in
the window). The full table, with
what was tested, is `docs/COVERAGE.md`.
