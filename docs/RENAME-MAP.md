# Rename map (Forge OS 2.0, unit A: the apps)

Every identity an app had, what it becomes, and what stays. Names and rules:
docs/FORGE-2.0.md. Unit B (ForgeDE, forge-comp, forge-shell, forge-daemon,
forge-portal, forgectl, the session files) is not part of this.

## Rules used everywhere

- App id `org.forgeos.<old>` becomes `org.forgeos.<new>`. It is the .desktop
  id, the GTK/Wayland app id, the WM class, the GApplication bus name and the
  icon name, all at once.
- Old commands stay as links in the new package, which `replaces`,
  `provides` and `conflicts` the old one.
- Data is not moved: the new folder if it is there, else the old one in place,
  else the new one. Helpers: `apps/forge_ui/lib/legacy.dart`,
  `apps/common/app_dir.hpp`, and `app_path` in the three shell scripts.
- Old app ids read as new ones: `de/crates/forge-ipc/src/legacy.rs` (pins,
  window rules) and its Dart copy (windows of a still-running old binary, the
  launcher's usage counts).
- Environment variables keep their names (`FORGE_NOTES_DIR`,
  `FORGE_LAUNCHER_QUERY`, ...): people and tests set them, nothing shows them.

## Apps

| App | Folder | Package and command | Old commands (links) | Old app id |
|---|---|---|---|---|
| Prospector | apps/forge-browser -> apps/prospector | forge-browser -> prospector | forge-browser | org.forgeos.browser |
| Ingot | apps/forge-files -> apps/ingot | forge-files -> ingot | forge-files | org.forgeos.files |
| Etch | apps/forge-notes -> apps/etch | forge-notes -> etch | forge-notes, forge-notes-rec | org.forgeos.notes |
| Daymark | apps/forge-calendar -> apps/daymark | forge-calendar -> daymark | forge-calendar | org.forgeos.calendar |
| Bloomery | apps/forge-store -> apps/bloomery | forge-store -> bloomery | forge-store | org.forgeos.store |
| Firebrand | apps/forge-gaming -> apps/firebrand | forge-gaming -> firebrand | forge-gaming | org.forgeos.gaming |
| Firebrand's daemon | apps/forge-gamed -> apps/firebrand-daemon | forge-gamed -> firebrand-daemon | forge-gamed, forge-gamed.service | |
| Cinder | apps/forge-arcade -> apps/cinder | forge-arcade -> cinder | forge-arcade | org.forgeos.arcade |
| Hallmark | apps/forge-shot -> apps/hallmark | forge-shot -> hallmark | forge-shot | org.forgeos.shot |
| Patina | apps/forge-themes -> apps/patina | forge-themes -> patina | forge-themes, forge-themekit | org.forgeos.themes |
| Quench | apps/forge-thermal -> apps/quench | forge-thermal -> quench | forge-thermal-app | org.forgeos.thermal |
| Firesteel | apps/forge-launcher -> apps/firesteel | forge-launcher -> firesteel | forge-launcher | org.forgeos.launcher |
| Temper | de/settings (stays) | forge-de-settings -> temper | forge-de-settings | org.forgeos.desktopsettings |
| Firstheat | apps/forge-welcome -> apps/firstheat | forge-welcome -> firstheat | forge-welcome | org.forgeos.welcome |
| Smithy | packages/forge-code -> packages/smithy | forge-code -> smithy | forge-code | org.forgeos.code |
| Drophammer | packages/forge-emacs -> packages/drophammer | forge-emacs -> drophammer | forge-emacs | org.forgeos.emacs |

Meniscus, Tongs, Bellows, Striker, Diecast, Weld and Smelter keep their names.

## Data, state, sockets and other identities

| App | Identity | New | Old, still used when the new one is absent | Note |
|---|---|---|---|---|
| Prospector | data, config, cache (`forgeos/<name>` under each XDG base; Qt derives them from the application name) | prospector | forge-browser | one choice for all three, so a profile is never split |
| Prospector | Secret Service attribute `application` | | forge-browser, always | changing it would sign everyone out |
| Prospector | single-instance socket `$XDG_RUNTIME_DIR/forge-browser-<uid>` | | kept | an old and a new binary must see each other |
| Prospector | `profile.lock` | in the profile folder | | follows the profile |
| Prospector | `forge://` pages | | kept | saved tabs and bookmarks use it |
| Ingot | `~/.config/forge/files.json`, `~/.cache/forgeos/files/thumbs` | | kept | no app name in them |
| Etch | config, data (models, tools), runtime state | etch (Windows: Etch) | forge-notes (Windows: Forge Notes) | |
| Etch | `~/Documents/Forge Notes` (Windows: `Documents\Forge Notes`) | | kept, also for new installs | the user's own folder |
| Etch | `/usr/share/etch/models` | etch | forge-notes | |
| Etch | Windows installer `AppId`, mutex `ForgeNotesSingleInstance` | | kept | the new setup upgrades the old install |
| Etch | release tags `forge-notes-v*`, `forge-notes-models` | | kept | published releases and the model download URL |
| Daymark | `~/.local/share/forgeos/calendar`, `~/.config/forge/calendar.json` | | kept | no app name in them |
| Firebrand | `~/.local/share/<name>` (library, covers, Wine prefixes), `~/.local/state/<name>` | firebrand | forge-gaming | prefixes hold absolute paths: never moved |
| Firebrand | socket `$XDG_RUNTIME_DIR/forge-gamed.sock` | | kept | a still-running old daemon answers the new app, so there are never two |
| Firebrand | `$XDG_RUNTIME_DIR/forge/gamed-holds.json`, `thermal-held-by-game` | | kept | shared with the OS's own tools |
| Patina | `~/.config/forge/<name>.json` | patina.json | forge-themes.json | |
| Patina | `~/.config/forge/theme.json`, `wallpapers.toml` | | kept | the OS's |
| Quench | the `forge-thermal` tool, `/etc/forge-thermal`, `forge-thermal.service`, polkit action `org.forgeos.thermal` | | kept | the OS's tool behind `forge thermal`, not the app |
| Firesteel | `~/.local/share/<name>/usage.json` | firesteel | forge-launcher | old ids in it are read as new |
| Firesteel | layer-shell namespace | firesteel | | |
| Firesteel, Daymark | `/etc/xdg/autostart/org.forgeos.<name>-autostart.desktop` | new id | | |
| Hallmark | layer-shell namespace, `$XDG_RUNTIME_DIR/<name>` (temporary files) | hallmark | | nothing to keep |
| Smithy | `NVIM_APPNAME`, so `~/.local/share`, `~/.local/state`, `~/.cache` | smithy | forge-code | one choice for all three |
| Smithy, Drophammer | `/usr/share/forge/{nvim,emacs}`, `~/.config/forge/emacs/user.el` | | kept | the OS's folders |
| Drophammer | `~/.local/share/<name>`, `~/.cache/<name>/eln` | drophammer | forge-emacs | |
| Temper | method channels, D-Bus: GApplication id only | org.forgeos.temper | | |

No app has a URL scheme of its own besides Prospector's `forge://`. No app
owns a D-Bus name besides its GApplication id.

## Who refers to the apps

The dock's defaults and the launcher (de/shell), window rules and pins
(de/crates/forge-ipc), the screenshot key (de/crates/forge-comp/src/input.rs),
app icon colours (de/crates/forge-daemon/src/icons.rs), "open file at line"
(de/crates/forge-bridge/src/api/ask.rs), the session target and install and
test tools (de/session, de/tools), the ISO (profile/), packages
(apps/*/PKGBUILD, packages/hearth, apps/build-packages.sh), CI
(.github/workflows), icons (branding-source/icons/generate.py), Weld, Bellows,
forge_widget_kit (which imports Daymark's package), utils/ and the docs.

## Menu entries under the old ids

`NoDisplay=true` entries are kept only where something in a user's home can
name the old .desktop id and nothing of ours can translate it:
`mimeapps.list` default applications, read by GIO and xdg-open. That is
Prospector, Ingot, Daymark, Smithy and Drophammer (the apps with `MimeType`).
They declare no `MimeType` themselves, so they never show under "Open with".
The other old ids have no entry: pins and window rules are translated.
Old icon names are links to the renamed drawings, for icon themes and old
entries.

## Upgrade notes

- `forge.toml`: app ids are read as new; command strings under `default_apps`
  and keybinds ("forge-files") stay as written and run through the old
  command links. The exception is the thermal role, whose old default named
  the CLI and not the app.
- A background process from before the upgrade (Firesteel, Daymark) keeps
  running until the next sign-in.
- A developer install under `~/.local` (utils/dev-install-app.sh) keeps its
  old bundle and commands, which win over the system's; remove it by hand.

## Remaining old names

From the final `git grep`, by reason. Left out of the search: FORGE-2.0.md,
this file, the dated documents (de/docs, HYPRLAND.md, RELEASES.md) and the
translation tables (legacy.rs, legacy.dart, legacy_test.dart).

| Where | Why it stays |
|---|---|
| PKGBUILDs: `replaces`, `provides`, `conflicts`, `ln -s`, "Was forge-..." | the upgrade itself |
| `org.forgeos.{browser,files,calendar,code,emacs}.desktop` and their install lines | hidden entries for mimeapps.list |
| "forge files", "forge browser", ... in `Keywords` and the search tests | searching the old name finds the app |
| `app_path`/`appPath` callers: paths.dart, util.cpp, launch.cpp, sources.dart, models.dart, engine.dart, etch-rec, install-linux.sh, the smithy and drophammer wrappers, early-init.el, and their tests | old data folders |
| `~/Documents/Forge Notes` | the user's folder, also for new installs |
| `forge-notes-v*`, `forge-notes-models`, `ForgeNotesSingleInstance`, etch.iss `[InstallDelete]` | published releases, the Windows upgrade |
| `forge-gamed.sock`, `forge-gamed.service` link | a running old daemon; units that name the old one |
| keyring `application=forge-browser`, socket `forge-browser-<uid>` | sign-ins; old and new browser must see each other |
| `forge-thermal`, `org.forgeos.thermal`, `FORGE_*` variables | the OS's own tool; variables keep their names |
| autostart checks naming `*-autostart.desktop` under old ids | a user who had switched autostart off |
| elisp `forge-files`, `forge-notes`, `forge-emacs-root`, ... ; C `forge_settings_*` (Meniscus) | code identifiers, not app names |
| Comments saying what something was called before 2.0 | history |

# Unit B: ForgeDE is Hearth

"Forge" alone stays the OS.

## New names

| Was | Now |
|---|---|
| ForgeDE (the desktop) | Hearth |
| forge-comp, forge-daemon, forge-portal, forgectl (crates, programs) | hearth-comp, hearth-daemon, hearth-portal, hearthctl |
| forge-shell (binary and Dart package `forge_shell`; folder stays de/shell) | hearth-shell (`hearth_shell`) |
| package forgede, packages/forgede | hearth, packages/hearth (replaces, provides, conflicts forgede) |
| /usr/lib/forgede, /usr/share/doc/forgede | /usr/lib/hearth, /usr/share/doc/hearth |
| forgede-session | hearth-session |
| forgede-{session.target,daemon,shell,polkit,wallpaper-login} | hearth-… |
| forgede.desktop | hearth.desktop (login entry) |

## Upgrades

| Case | How |
|---|---|
| Package upgrade | forge-comp, forge-daemon, forge-portal, forgectl, forgede-session are links. forgede.desktop stays, `NoDisplay=true`, and starts Hearth (autologin). SDDM's greeter skips hidden entries, so hearth.install rewrites a remembered `forgede.desktop` in /var/lib/sddm/state.conf. New ISO installs say hearth. |
| tools/install.sh over a hand-installed ForgeDE | Old-named files and /usr/lib/forgede are not touched; a link is made only where nothing is there (or ours is). The old login entry stays visible beside Hearth. |
| Leftover state | hearth-session stops hearth-session.target and forgede-session.target unless a compositor of either name runs. While an older desktop runs elsewhere with its target active, Hearth starts no services. hearth-daemon, -shell and -polkit `Conflicts=` the forgede ones, so starting either set stops the other. |
| forge.toml | `forgectl …` runs through the link (or the older program); defaults write `hearthctl`. |
| Special protocols | hearth-comp never allows them by program name or path: virtual keyboard and security context go to every client that did not come in through a security context (`ClientState.sandboxed`); layer shell and screencopy go to every client. Nothing to rename, nothing wider. |

## Shared by both desktops after a hand install over the old one

install.sh overwrites: /usr/bin/{forge-fetch, forge-livewall, forge-gpu-env,
forge-logout, forge-record, forge-theme-sync}, /usr/bin/temper (now points into
/usr/lib/hearth), the forge-{automount, clipboard-image, clipboard-keep,
clipboard-text, tongs, livewall, wallpaper-rotate} units (the first five belong
to both targets; rotate calls hearthctl), /etc/pam.d/forge-lock,
/etc/gamemode.ini, the udev rule, forge.portal, forge-portals.conf, the portal's
D-Bus service file (starts hearth-portal), org.forgeos.temper.desktop and the
icons, wallpapers, fetch presets, logos, shaders and app-icon set.

## Must stay

XDG_CURRENT_DESKTOP, DesktopNames and OnlyShowIn `Forge`; `FORGE_*`; forge.sock
and forge-daemon.sock (an old and a new daemon must meet on one socket);
~/.config/forge, ~/.local/state/forge; the `forge` command; D-Bus
org.forgeos.Forged and org.freedesktop.impl.portal.desktop.forge; PAM service
forge-lock; the udev rule.

## Kept under "forge": OS tools and internals

| Name | Why |
|---|---|
| forge-ipc, forge-bridge (crates, `package:forge_bridge`), forge-palette, forge-wallpaper, forge-app-icons (crates) | internal libraries |
| forge-fetch, forge-livewall | OS tools: the fetch screen and the live wallpaper, named in settings and unit files |
| forge-lock (PAM), forge-logout, forge-record, forge-gpu-env, forge-theme-sync | OS helpers |
| forge-{automount,clipboard-*,tongs,livewall,wallpaper-rotate} units | OS services, shared with the older desktop |
| layer-shell namespaces forge-bar, forge-overlay, forge-widgets, forge-dock, forge-playing, forge-livewall | the contract between shell, apps and compositor, not program names |
| org.forgeos.shell (application id) | identity |

## Remaining old names (Unit B)

From `git grep`, leaving out FORGE-2.0.md, this file and the dated documents.

| Where | Why it stays |
|---|---|
| install.sh, install-test.sh, PKGBUILD, forgede.desktop | the links, the old entry, `replaces` and the tests of them |
| hearth-session, hearth-*.service, shared forge-* units | stopping and excluding the older desktop's units and compositor |
| `forge-daemon.sock` | above |
| apps/tongs/lib/actions.dart | tries hearthctl, then forgectl |
| settings' memory page | reads the old process names too |
| "forgede settings" (Temper's keywords), "forgede" (hearth.desktop's), comments saying "before 2.0", README's history line | search and history |
| `forge-completion`, `forge-shell-has-a-server` (Drophammer) | elisp identifiers |
