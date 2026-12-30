# forge-login: Forge's login screen

`hearth-comp --greeter` under greetd, in place of SDDM. Installing the package
changes nothing.

| Command (as root) | Does |
|---|---|
| `forge-login enable` | Forge's login screen from the next start; autologin set in SDDM is kept |
| `forge-login disable` | back to SDDM from the next start |
| `forge-login status` | `forge`, `sddm`, `other` or `fallback` |
| `forge-login autologin USER [SESSION]` / `off` | autologin under greetd |

**From a black screen:** Ctrl+Alt+F3, log in, `sudo forge-login disable`,
restart. SDDM stays installed.

**Watchdog:** a start in which the greeter never put a frame on a screen counts
as failed; after two, `forge-greetd.service` switches back to SDDM and starts
it (`status` says `fallback` until `enable` is run again).

**Each person's look** (wallpaper, theme, keyboard, scale) is copied by their
own session into `/var/lib/forge-login/users/<uid>/`; only they can write it
and the greeter reads it as untrusted input. A new account gets its folder at
the next start of the login service.

Tests: `tests/run.sh` (scripts, on a stand-in system); the greeter's own are
`cargo test -p hearth-comp greeter`.
