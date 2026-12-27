# Step 12: one icon look for every app (27 December 2026)

The user: "add 1500 icons most commonly used and add them dynamically to the
apps installed - my theory it should look uniform".

## Look

Every app gets Forge's own tile (branding-source/icons/generate.py): squircle,
two-tone 160deg gradient, light top edge, white glyph at one optical size.
Only the glyph says which app it is.

## The set: 1,500 apps

Chosen by use: Flathub's most installed, plus common Arch desktop apps that
Flathub lacks (terminals, editors, launchers, system tools) and every app
installed on the user's laptop. Duplicates and nightly variants share an icon.

Glyph, first that fits:
1. Arcticons line drawing (CC BY-SA 4.0): same white line style as ours.
2. Simple Icons mark (CC0), solid.
3. A Lucide symbol picked for what the app does (by hand for the 200 most used,
   by name, summary and category for the rest).

Measured: 377 of the 1,500 match 1 or 2 by name. So most of the long tail are
symbols, not logos. No app may get another app's logo: name matches in
Arcticons are phone apps, so check generic names (Boxes, Clocks, Calendar) and
prefer 3 in doubt. Ship the licences and a credits file.

Data: one file, glyphs stored once, plus aliases (desktop ids, icon names,
binary names, StartupWMClass) -> glyph + brand colour. Installed to
/usr/share/forge/app-icons. The generator is a Rust tool, not Python, and works
from a pinned, committed snapshot: a build never needs the network.

## Dynamic

forge-daemon draws tiles for the apps that are installed, and only those:
- at start, when the accent, mode or setting changes, and when an applications
  folder changes (inotify; system, user, Flatpak);
- into ~/.local/share/forge/app-icons/<desktop id>.svg, its own folder. It never
  writes over an app's icon in hicolor. Removed apps' tiles go.
- then Event::IconsChanged, which the shell already handles.
forge-bridge's desktop_apps/icon_for take such a tile first, else as today.

An app outside the set: its own logo on the same tile, a bit smaller. Game art
(steam_icon_*) keeps its picture, cut to the squircle. Never a letter if the app
has any icon.

## Colour

appearance.app_icons as today: "accent" uses the tones() family in icons.rs, with
a steady hue step per app so neighbours differ; "original" uses the brand colour
through the same contrast rules (white glyph at 3:1 or better).
New: appearance.uniform_icons (default true); off = every app's own icon.

## Done when

- a contact sheet of all 1,500 and a picture of the launcher and dock with the
  user's real apps, both looked at;
- tests: matching, no wrong logo for a list of traps, add and remove an app,
  contrast at the 14 test accents, own icons untouched;
- drawing 100 apps takes under 200 ms, idle stays at 0 frames.
