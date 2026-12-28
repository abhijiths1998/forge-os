# Firstheat: first-boot onboarding + Keyboard Dojo

The welcome screen for Forge OS (Hearth). Shows first-boot choices
(Flathub for the user when no one has added it, media codecs, optional extra
apps; installed with pamac, what is there already shows as done) plus the
Keyboard Dojo tutorial that teaches the most important shortcuts through
guided, interactive exercises.

Flutter on forge_ui. The .desktop, PKGBUILD and README live next to this.

```sh
flutter analyze && flutter test
flutter build linux --release --no-tree-shake-icons
```

Not verified on hardware: the first-boot flow itself and the QEMU install.
