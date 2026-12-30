# forge-login: Forge's login screen

`hearth-comp --greeter` under greetd, in place of SDDM. Installing the package
changes nothing.

| Command (as root) | Does |
|---|---|
| `forge-login enable` | Forge's login screen from the next start; autologin set in SDDM comes along (see below) |
| `forge-login disable` | back to the one before (SDDM) from the next start; another login screen chosen since is left alone |
| `forge-login status` | `forge`, `sddm`, `other` or `fallback` |
| `forge-login autologin USER [SESSION]` / `off` | autologin under greetd |

**Autologin:** greetd's configuration is made anew before each of its starts
(`/run/forge-login/greetd.toml`). One copied from SDDM holds only while SDDM's
own configuration still names that person: turned off there (or unreadable),
the password is asked for, and the journal says so. One set with
`forge-login autologin` stands until `autologin off`. Temper has no autologin
switch.

Each switch makes the new `display-manager.service` link beside the old one
and renames it over, so a power cut
leaves one login screen or the other. `enable` is safe to repeat.

**Who calls `enable`:** for now only the person. Once this package carries
`/usr/share/forge-login/for-everyone` (to be added to the PKGBUILD when the screen
has been tried on real computers): Rekindle, once an update is marked good (again at each
start if it failed). A fresh installation is not an update, so the installer
calls it: `profile/airootfs/usr/local/bin/forge-postinstall.sh`, after it
removes the live session's autologin.

**From a black screen:** Ctrl+Alt+F3, log in, `sudo forge-login disable`,
restart. SDDM stays installed.

**Watchdog:** a start fails when the greeter ends with neither a login nor
having been told to stop (with or without a picture first: greetd itself ends
"successfully" then), when it never put a picture on a screen, or when greetd
fails; a greeter that has shown nothing after 45 s ends itself.
After two failed starts `forge-greetd.service` switches back to SDDM and starts
it (`status` says `fallback` until `enable` is run again). If the service stops
for good any other way, `forge-login-fallback.service` does the same, and so
does `forge-login-deadline.service` when for 90 s there has been no login
screen with a picture and nobody logged in, whatever the reason. Only a
login, or a login screen that stayed a minute until it was stopped on purpose,
forgets earlier failures.

**Who is listed:** accounts from 1000 (and systemd-homed's) with a login shell
that the system enumerates. "Other user" takes any other name. `enable` refuses
when nobody would be listed.

**Each person's look** (wallpaper, theme, keyboard, scale) is copied by their
own session into `/var/lib/forge-login/users/<uid>/`; only they can write it
and the greeter reads it as untrusted input. A new account gets its folder at
the next start of the login service; a removed or renamed account's folder is
dropped then.

Tests: `tests/run.sh` (scripts, on a stand-in system); the greeter's own are
`cargo test -p hearth-comp greeter`.
