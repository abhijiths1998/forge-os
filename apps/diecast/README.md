# Diecast

Turns a website into an app: its own window, icon and launcher entry, sign-in
remembered. The page runs in an installed Chromium-family browser (Brave, else
Chromium, Chrome, Edge, Vivaldi) with `--app=URL`.

    diecast                                  the window
    diecast add URL [--name N] [--shared] [--allow-http]
    diecast list
    diecast open ID
    diecast remove ID [--keep-data] [--yes]

## What it writes

    ~/.local/share/applications/org.forgeos.diecast.<id>.desktop   Exec=diecast open <id>
    ~/.local/share/icons/hicolor/<size>/apps/org.forgeos.diecast.<id>.png
    ~/.local/share/diecast/apps.json
    ~/.local/share/diecast/profiles/<id>/                          separate sign-in only

## Sign-in

* Separate (default): its own `--user-data-dir`, and `--password-store=gnome-libsecret`
  on Forge, so cookies are encrypted with a key kept in the keyring. With no
  keyring service running, Chromium falls back to a built-in key (v10).
* Shared: the browser's `Default` profile. Diecast never reads or changes it.
  If your accounts are in another browser profile, use separate.

## Window app ids

Chromium names an `--app` window on Wayland
`<browser>-<host>__<path, unfit characters as _>-<profile folder>`; the port,
query and fragment are left out. `--class` has no effect. Separate apps use the
profile folder `dc-<id>`, so two apps of one page stay apart; two shared apps of
one page cannot, and the second is refused. Verified with Brave 158.

## Network

Only https (http for this computer, or after a warning). Requests carry no
cookies, are capped in size, time and redirects, connect to the address that was
checked, and a public page cannot lead them to this computer or the local
network. No proxy is used. SVG icons are not used.

## Test

    flutter analyze && flutter test
    flutter build linux --release && dart compile exe bin/diecast.dart -o build/diecast-cli
    test/e2e.sh            # in de/tools/shot.sh's headless desktop
