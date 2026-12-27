# Forge OS 2.0

Decided with the user on 2026-12-27. Only the OS is called Forge; every app has its own forging name.

## Names (locked)

| Was | Name | Command and package |
|---|---|---|
| ForgeDE | Hearth | hearth |
| Forge Browser | Prospector | prospector |
| Forge Files | Ingot | ingot |
| Forge Notes | Etch | etch |
| Forge Calendar | Daymark | daymark |
| Forge Store | Bloomery | bloomery |
| Forge Gaming | Firebrand | firebrand |
| Forge Arcade | Cinder | cinder |
| Forge Shot | Hallmark | hallmark |
| Forge Themes | Patina | patina |
| Forge Thermal | Quench | quench |
| Forge Launcher | Firesteel | firesteel |
| Settings | Temper | temper |
| Forge Welcome | Firstheat | firstheat |
| Forge Code | Smithy | smithy |
| Forge Emacs | Drophammer | drophammer |
| Meniscus | Meniscus | meniscus |

"Still Water" stays the name of the glass design.

## New apps, each its own program

1. Tongs: clipboard history, emoji and symbol picker (Super+V)
2. Bellows: voice typing anywhere, speech recognised on this computer
3. Striker: assistant that changes settings, with Undo
4. Diecast: websites as apps
5. Weld: phone link (KDE Connect protocol)
6. Smelter: opens .deb, AppImage, Windows and Android packages

## Order

1. Prospector: cookies encrypted with a keyring key
2. The rename, with user data, pins, shortcuts and default apps carried over
3. The six apps, one at a time, each ready to try
4. Merge Forge Notes 1.3.1 from origin/master
5. Browser security review, version 2.0, ISO build and test

## Rename rules (unit 2)

- App ids keep the vendor part: `org.forgeos.notes` becomes `org.forgeos.etch`. Forge OS is the vendor, so `org.forgeos` stays.
- Commands, packages, window titles, menu entries and source folders take the new names. Packages carry `replaces`, `provides` and `conflicts` for the old ones, and the old commands stay as links for the whole 2.x line.
- `~/.config/forge` (theme, wallpapers, desktop settings) belongs to the OS and stays where it is. So does the `forge` command.
- App-owned folders (`forge-notes`, `forge-gaming`, `forgeos/forge-browser`, `forge-code`, `forge-emacs`) are found under the old name when the new one is absent. Moving them is a separate, tested step that keeps a copy.
- `~/Documents/Forge Notes` is the user's own folder: never renamed or moved; Etch keeps reading it.
- Firebrand's Wine prefixes hold absolute paths: they are not moved.
- Pins, default apps, window rules, shortcuts and autostart entries in forge.toml accept both old and new ids.
- Hearth's parts: forge-comp, forge-shell, forge-daemon, forge-portal and forgectl become hearth-comp, hearth-shell, hearth-daemon, hearth-portal and hearthctl. The login entry changes last, with the old session kept installed as a way back.
- Version: 3.0 was never released, so the OS becomes 2.0.
