# Forge Browser

Forge OS's web browser: Qt WebEngine (Chromium) in a Qt Widgets window, so
Darkly and the ForgeGlass colours give it the same translucent glass
toolbar and tabs as the rest of the desktop.

- **Ad and tracker blocking, built in** (`src/adblock.cpp`): EasyList,
  EasyPrivacy and Peter Lowe's list, downloaded on first run and refreshed
  weekly (checked hourly while running, each file by its own date) into `~/.cache/forgeos/forge-browser/filters` (a small built-in list
  covers the time before). Network rules block requests in a
  `QWebEngineUrlRequestInterceptor` — plain `||domain^` rules by hash lookup,
  the rest indexed by a token the URL must contain — and element-hiding rules
  become CSS. The shield in the toolbar shows what was blocked and turns
  blocking off per site. Not supported: scriptlets and procedural cosmetic
  filters (uBlock Origin's `+js()`, `:has-text()`...), so YouTube's own
  video ads can still get through.
- **New tab page** (`forge://newtab`): clock, search and your bookmarks or
  most visited sites over the Forge Glass wallpaper, in the desktop theme's
  colours (it updates when the theme changes). Tiles are letters, not
  favicons fetched from a third party.
- **Vertical tabs** (menu, or Ctrl+Shift+,): a tab sidebar on the left
  (`src/tabsidebar.cpp`) that is expanded (icon and title), collapsed
  (icons only; resting the pointer on the strip rolls it open over the page
  Brave-style, until the pointer leaves) or auto-hidden: hidden until the pointer reaches the
  window's left edge, then it slides out over the page and away again when
  the pointer leaves (Ctrl+\ or the eye/pin button). Drag to reorder,
  middle-click or right-click to close. The choice is remembered.
- Tabs restore on restart; bookmarks (Ctrl+D) and history feed the address
  bar's suggestions; searches go to DuckDuckGo.
- One process: `forge-browser URL` from another app opens a tab in the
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
- HTTP addresses are upgraded to HTTPS (not localhost or LAN addresses); if
  that fails you're asked before anything is sent in the clear, and "Continue
  once" covers that tab and site only. Certificate errors block the page; HSTS
  and pinned ones can't be bypassed.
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
  punycode, and invisible or direction-changing characters stay encoded. A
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
  outside private windows, always), never for insecure pages; screen sharing asks every time.
  Links to other programs ask first. Risky downloads ask first, are never
  opened by clicking them in the list, and existing files aren't overwritten.
- Private windows keep no history, cookies or cache on disk (files you
  download and bookmarks you add stay).

### Which Chromium security patches you have

Menu, **About Forge Browser**: "Chromium security patches up to" is
`qWebEngineChromiumSecurityPatchVersion()`. Qt WebEngine builds on an older
Chromium (the other number) and backports security fixes to it; the patch
level moves only when the `qt6-webengine` package is updated, so keep the
system up to date.

### Compared with Brave

| Protection | Forge Browser |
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

Data: profile and bookmarks/history in `~/.local/share/forgeos/forge-browser`,
settings in `~/.config/forgeos/forge-browser.conf`.

DRM (Netflix, Spotify web, Prime Video, Disney+) uses Widevine from
`chromium-widevine` (Chaotic-AUR, on the ISO). Qt WebEngine doesn't search
its `/usr/lib/chromium` path itself, so `main.cpp` passes `--widevine-path`
when the CDM is there. Check it at `chrome://media-internals` or
https://bitmovin.com/demos/drm.

Build: `cmake -S . -B build -G Ninja && ninja -C build` (needs `libpsl`).

Tests: `tests/run.sh [build-dir]` loads real pages from local HTTP/HTTPS
servers, with a private home directory and its own certificate authority
(needs `openssl`, `certutil` from `nss`, `dbus-run-session` and Qt's private
GUI headers).
