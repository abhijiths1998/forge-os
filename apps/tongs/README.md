# Tongs

Clipboard history, emoji and symbols in one overlay, for Forge OS (Super+V;
Super+. opens the emoji tab). It opens on the screen the pointer is on.

    tongs                      open or close
    tongs clipboard|emoji|symbols
    tongs hide | quit
    tongs --background         start hidden (for the session), so the first
                               opening is instant too

| Keys | |
|---|---|
| type | search |
| arrows, Enter | choose and pick (copies, then pastes where the compositor allows) |
| Shift+Enter | only copy |
| Delete | remove the entry |
| Ctrl+P | pin or unpin |
| Ctrl+Shift+Delete, then Enter | clear the history (pins stay) |
| Tab, Ctrl+1/2/3 | change tab |
| PageUp, PageDown | change category |
| Ctrl+T | skin tone |
| Esc, or a click outside | close |

## How it works

- History is what `cliphist` records (the session's `forge-clipboard-*`
  services). Tongs reads it with `cliphist list` and `decode`; entries are
  named on stdin, never on a command line.
- Pins, recent emoji and the skin tone are in `~/.local/share/tongs`, folder
  0700 and files 0600. Pins hold a copy of their contents, so they survive
  clearing the history.
- Pasting is `tongs-paste`, a separate helper that sends Ctrl+V
  (Ctrl+Shift+V to a terminal) through `zwp_virtual_keyboard_v1`. Without
  that protocol, or if it fails, the entry is only copied.
- Nothing goes online. There is no GIF search, as it would send what you type
  to another company.
- Passwords: apps that mark a copy with `x-kde-passwordManagerHint=secret`
  are left out of the history. `wl-paste --watch` sets
  `CLIPBOARD_STATE=sensitive` for such a copy and `cliphist store` skips it,
  so the recording side needs nothing more. Apps that don't set the hint are
  recorded like any other copy.

## Emoji data

`assets/emoji.json` is built by `tool/gen_emoji.dart` from Unicode's
`emoji-test.txt` (Emoji 18.0) and CLDR 49.1's English annotations, both under
the Unicode License v3 (`assets/LICENSE-unicode`). Emoji the installed
`noto-fonts-emoji` is too old to draw are left out.

To update: put `emoji-test.txt` (unicode.org/Public/emoji/latest/) and CLDR's
`common/annotations/en.xml` and `common/annotationsDerived/en.xml` (saved as
`annotations.xml` and `annotationsDerived.xml`) in a folder, then
`dart run tool/gen_emoji.dart FOLDER`.

Emoji are drawn with `noto-fonts-emoji` named first (`lib/emoji_style.dart`);
without a colour font the tab says so. `tool/emoji_check.dart` draws every
emoji in a desktop and lists any that a text font drew (see its header).

`linux/helper/virtual-keyboard-unstable-v1.xml` is the wlroots protocol
description, under the MIT licence written in the file.

## Building

    flutter test
    flutter build linux --release --no-tree-shake-icons
