# Prospector

Forge OS's web browser: Qt WebEngine (Chromium) in a Qt Widgets window that
looks like the rest of the desktop. Its colours, window dots and shapes are
forge_ui's (`src/glass.cpp`), read from `~/.config/forge/theme.json` and
followed live; under Hearth the compositor's glass is behind the window.

- **Ad and tracker blocking, built in** (`src/adblock.cpp`): EasyList,
  EasyPrivacy and Peter Lowe's list, downloaded on first run and refreshed
  weekly (checked hourly while running, each file by its own date) into `~/.cache/forgeos/prospector/filters` (a small built-in list
  covers the time before). Network rules block requests in a
  `QWebEngineUrlRequestInterceptor` — plain `||domain^` rules by hash lookup,
  the rest indexed by a token the URL must contain — and element-hiding rules
  become CSS. The shield in the toolbar shows what was blocked and turns
  blocking off per site. Not supported: scriptlets and procedural cosmetic
  filters (uBlock Origin's `+js()`, `:has-text()`...), so YouTube's own
  video ads can still get through.
- **New tab page** (`forge://newtab`): clock, search and your bookmarks or
  most visited sites over the desktop's wallpaper, in the theme's colours
  (both update when they change). Tiles are letters, not
  favicons fetched from a third party.
- **Vertical tabs** (menu, or Ctrl+Shift+,): a tab sidebar on the left
  (`src/tabsidebar.cpp`) that is expanded (icon and title), collapsed
  (icons only; resting the pointer on the strip rolls it open over the page
  Brave-style, until the pointer leaves) or auto-hidden: hidden until the pointer reaches the
  window's left edge, then it slides out over the page and away again when
  the pointer leaves (Ctrl+\ or the sidebar button). Drag to reorder,
  middle-click or right-click to close. The choice is remembered.
- Tabs restore on restart; bookmarks (Ctrl+D) and history feed the address
  bar's suggestions; searches go to DuckDuckGo.
- One process: `prospector URL` from another app opens a tab in the
  running browser (the two ends check they belong to the same user).

## Privacy and security

The shield button switches ads, third-party cookies, HTTPS upgrades and
fingerprint protection per site; **Privacy & security** in the menu has the
global switches, Secure DNS, clear-on-exit and the permissions you've given.
What you switch or allow in a private window stays in private windows and is
forgotten with the last one.

- Pages run in Chromium's sandbox. Of the Chromium switches (command line or
  `QTWEBENGINE_CHROMIUM_FLAGS`), only a list of graphics, Wayland, scaling,
  media and logging ones is accepted (`src/launch.cpp`); anything else, quoted
  values, and environment variables that replace the engine's processes make
  the browser refuse to start unless given `--allow-unsafe-flags`, which is
  for developers. This guards against mistakes and copied "fixes", not against
  a program that already runs as you.
- HTTP addresses are upgraded to HTTPS (not localhost or LAN addresses), a
  server's redirect to HTTP too (refused before it is followed, then asked for
  over HTTPS; a form resent by a 307 loses its body); if
  that fails you're asked before anything is sent in the clear, and "Continue
  once" covers that tab and site only. Certificate errors block the page; HSTS
  and pinned ones can't be bypassed.
- Cookies are never on disk in the clear (`src/cookievault.cpp`). The engine
  keeps them in memory; they are saved to `cookies.vault`, encrypted
  (XChaCha20-Poly1305) with a key held in the keyring (GNOME Keyring, KWallet:
  "Prospector cookie key"), and put back at the next start. Without a keyring,
  or while it is locked, they last until the browser closes, you're told, and
  an existing vault is left alone; one that won't decrypt is kept as
  `cookies.vault.bad`. The plaintext database of earlier versions is taken
  over and then deleted (not overwritten on the disk); while there is no
  keyring it stays, you're told it is unencrypted, and cookies you sign out of
  are removed from it. Only the holder of `profile.lock` writes. Qt's cookie API can't
  say everything about a cookie: one set since the last start comes back as
  `SameSite=Lax` (so a sign-in relying on `SameSite=None` may need repeating)
  and a partitioned (CHIPS) one loses its partition. This protects the file,
  not a running session: a program running as you can still ask an unlocked
  keyring for the key. Site storage (localStorage, IndexedDB, service workers,
  cache), history, bookmarks and the saved tabs' addresses are **not**
  encrypted.
- No core dumps (they would hold the cookies and their key): the core size
  limit and `coredump_filter` are zeroed for the browser and the engine's
  processes. Other programs of yours can still read its memory: making it
  undumpable would also make the desktop portals (screen sharing) refuse it.
- Third-party cookies blocked, tracking parameters removed from page
  addresses, cross-site referrers cut to the origin, Sec-GPC sent, no
  `<a ping>` or DNS prefetch, WebRTC limited to public interfaces.
- Malware and phishing hosts are blocked from URLhaus (through
  [urlhaus-filter](https://gitlab.com/malware-filter/urlhaus-filter)) and the
  phishing-filter list, downloaded into the cache and matched locally. Each
  list is refreshed once it is 12 hours old, checked hourly while the browser
  runs; a failed or broken download keeps the old file and is retried after
  growing waits. Privacy & security shows each list's size, date and errors.
  **This is not Google Safe Browsing**: far fewer sites, only as fresh as the
  last download, and no check of downloaded files.
- The address bar shows the page that is actually loaded (not one still on
  its way), except for what you are typing. Lookalike host names are shown in
  punycode (ICU's UTS 39 "highly restrictive" profile, plus rules for
  one-script and kana lookalikes and a short list of well-known names with
  added accents; no list of every popular site), and invisible or
  direction-changing characters stay encoded. A
  full-screen page is announced with its host.
- Fingerprinting: canvas, WebGL and audio readings get small noise, and core
  count and memory are reported as at most 2, 4 or 8, stable per site (per
  `resources/psl.txt`, a copy of the Public Suffix List that has to be
  refreshed by hand) until the browser closes. It is injected JavaScript, so a
  determined script can get around it: in a worker; from an empty frame's own
  `onload` or a custom element callback, which can run before the frame is
  patched; by reading WebGL pixels into a buffer object.
- Client Hints (processor architecture, platform and full browser version) are
  left as the engine reports them: its headers give the same values to any site
  that asks, and a script answer that disagrees marks the browser as altered.
- Permissions are refused unless you allow them (once, this session or,
  outside private windows, always), never for insecure pages.
- Screen sharing asks every time: one question naming the site (a screen or a
  window), then the system picker, which alone can start a capture; no sound.
  Qt WebEngine's own `getDisplayMedia()` would open three pickers on Wayland,
  so `resources/capture.js` replaces it with Chromium's older form. The engine
  refuses that form unless `ScreenCaptureEnabled` is on: it is off, and on only
  from your yes until the request has been checked (at most 3 s). The setting
  is per tab, so a frame in that tab asking in the same moment would get a
  system picker too. A page that digs out the engine's own `getDisplayMedia()`
  is refused.
  Links to other programs ask first, and after a
  refusal not again until you click or type in the page. Risky downloads ask first, are never
  opened by clicking them in the list, and existing files aren't overwritten.
- Private windows keep no history, cookies or cache on disk (files you
  download and bookmarks you add stay).

### Which Chromium security patches you have

Menu, **About Prospector**: "Chromium security patches up to" is
`qWebEngineChromiumSecurityPatchVersion()`. Qt WebEngine builds on an older
Chromium (the other number) and backports security fixes to it; the patch
level moves only when the `qt6-webengine` package is updated, so keep the
system up to date.

### Compared with Brave

| Protection | Prospector |
|---|---|
| Chromium sandbox | Have |
| Security patch speed | Partial: Qt's backports arrive weeks after Chrome and Brave |
| Ad and tracker blocking | Partial: EasyList, EasyPrivacy, Peter Lowe; no scriptlets or procedural filters |
| CNAME uncloaking | Don't have: Qt's interceptor can't see DNS answers |
| HTTPS upgrade and warning | Have (top-level pages) |
| Certificate and HSTS errors | Have |
| Third-party cookie blocking | Have (no per-cookie viewer) |
| Query-parameter stripping, referrer trimming, GPC | Have (GPC isn't visible inside web workers) |
| Ad-interest APIs (Topics, etc.) off | Have |
| Fingerprint farbling | Partial: JavaScript level, with the gaps above; not workers, fonts, plugins list, screen or TLS |
| Safe Browsing | Don't have: two local host lists instead |
| Download protection | Partial: asks by file type; no reputation or malware scan |
| Permissions | Have |
| Private windows | Have |
| Private windows with Tor | Don't have |
| Secure DNS | Partial: your own DoH server, or the system resolver; no automatic mode |
| Extensions, password manager, sync | Don't have |

Some things can break sites: third-party cookie blocking (embedded logins,
some payment forms), fingerprint protection (canvas-heavy editors, games, bot
checks), the lack of clipboard access from page scripts until you allow it,
and HTTPS upgrades on sites with a broken HTTPS. Turn the matching shield off
for that site.

Data: profile, `cookies.vault` and bookmarks/history in `~/.local/share/forgeos/prospector`,
settings in `~/.config/forgeos/prospector.conf`.

DRM (Netflix, Spotify web, Prime Video, Disney+) uses Widevine from
`chromium-widevine` (Chaotic-AUR, on the ISO). Qt WebEngine doesn't search
its `/usr/lib/chromium` path itself, so `main.cpp` passes `--widevine-path`
when the CDM is there. Check it at `chrome://media-internals` or
https://bitmovin.com/demos/drm.

Build: `cmake -S . -B build -G Ninja && ninja -C build` (needs `libpsl`, `icu`,
`libsecret`, `libsodium`, `sqlite`).

Tests: `tests/run.sh [build-dir]` loads real pages from local HTTP/HTTPS
servers, with a private home directory and its own certificate authority
(needs `openssl`, `certutil` from `nss`, `dbus-run-session`,
`gnome-keyring-daemon`, `secret-tool` and Qt's private GUI headers). Each test
starts its own throwaway keyring.
