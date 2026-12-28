# Firstheat: first-boot onboarding + Keyboard Dojo

The welcome screen for Forge OS (Hearth). Shows first-boot choices
(Flathub for the user when no one has added it, media codecs, optional extra
apps; installed with pamac, what is there already shows as done) plus the
Keyboard Dojo tutorial that teaches the most important shortcuts through
guided, interactive exercises.

"Everything for games" and the other groups come from
`/usr/share/forge/groups.json` (packages/forge-groups; `FORGE_GROUPS` names
another file), all unchecked, with download sizes asked from pacman. They go
into the same pamac run as the rest. A card without a working NVIDIA driver
gets a line too: `pkexec forge-nvidia install`, a second password question,
run before pamac.

The AI assistant has only a card here, with a button that opens Mettle
(apps/mettle), where its model is chosen.

Flutter on forge_ui. The .desktop, PKGBUILD and README live next to this.

```sh
flutter analyze && flutter test
flutter build linux --release --no-tree-shake-icons
```

Not verified on hardware: the first-boot flow itself and the QEMU install.
