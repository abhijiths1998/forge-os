# Touchstone: what is built, and how the rest gets wired

Unit 1 (done) is the engine in `de/crates/touchstone`: policy, store, activity
log, broker, `touchstone run`, and tests. Nothing in the desktop calls it yet.
Until the units below are in, no user is protected by it.

## Decisions

### Folder access while an app runs

Measured on this kernel (6.18, bubblewrap 0.13.1) before choosing:

| Way | Result |
|---|---|
| Unmount inside the running box (join its user and mount namespace, `umount2(MNT_DETACH)`) | Works, unprivileged, with and without `--disable-userns`. New opens fail at once. Open files and the working directory survive. |
| Add a mount to a running box | Not possible unprivileged: the source lives in the host's mount namespace. It would need an extra, shared namespace around every box. |
| Document portal (FUSE) | Live grant and revoke per file or folder, per app id. Right for "files you pick". Not testable in the build sandbox (no FUSE there). |
| Own FUSE file system | A new, large, security-critical piece. Not worth it. |

So: **taking a folder away is immediate** (`Effect::NowButOpenFilesStay`: what is
already open stays until restart), **giving a folder needs a restart**, and
**files the user picks** come live through the document portal
(`$XDG_RUNTIME_DIR/doc/by-app/<id>` is bound into the box). An app allowed user
namespaces may have copied the mount, so for it the answer is `NeedsRestart`.
If the unmount fails, the launcher closes the app.

### Network

A box either has its own empty network namespace or the host's. Taking the
network back therefore needs a restart, and the broker says so. A later unit can
give each box its own namespace with `passt` (not installed today): revoking
would then be immediate, and local services would be out of reach.

### The portals

The bus proxy runs in its own small bubblewrap with a `/.flatpak-info` and
`$XDG_RUNTIME_DIR/.flatpak/<instance>/bwrapinfo.json`. Verified with
xdg-desktop-portal 1.22.1: without them it takes a box for a host program and
trusts it; with them it logs `org.flatpak app '<our id>'`. Its permission store
is the one Flatpak uses. For our boxes Touchstone writes only `no` or `ask`
there (never `yes`, except notifications), so every use comes back to the broker.
For Flatpaks it reads that store as the truth and writes `yes` on "Always".

## The protocol

Socket `$XDG_RUNTIME_DIR/touchstone.sock` (0600). Frames as in forge-ipc:
4-byte little-endian length, MessagePack; 1 MiB at most. Types are in
`touchstone::ipc`; Rust parts use `touchstone::ipc::Client`.

- `ClientMsg::Hello{name, version:1}` gets `ServerMsg::Welcome{version, token}`.
- `ClientMsg::Request{id, token, req}` gets `ServerMsg::Reply{id, result}`.
- `ClientMsg::Subscribe` turns events on. A subscribed Prompter is what makes
  questions possible at all.
- Every piece must be written by the process that connected (SCM_CREDENTIALS).

A role comes from the program's path (`server::Roles::installed`). **Each unit
must check that `readlink /proc/<pid>/exe` of its installed program is in that
list**, or it gets "this program may not ask that".

| Request | Role | Reply |
|---|---|---|
| `Register(Launch)`, `Ready{instance, pids}` | Launcher | `Registered{instance, grants}`, `Ok` |
| `Check{subject, permission, app_words}` | Gate | `Decision(bool)`, possibly a minute later |
| `InUse{subject, permission, on}` | Gate | `Ok` |
| `Locked(bool)` | Gate, Prompter | `Ok` |
| `Answer{question, nonce, allow: Option<Term>}` | Prompter | `Ok` or "too soon" |
| `Apps`, `Stop{app, permission, close_app}` | Admin, Prompter | `Apps{..}`, `Changed(Effect)` |
| `Set{app, permission, setting}`, `TakeEverything{app}`, `SetKind{app, kind, password}`, `SetFlags{app, x11, userns, gpu}`, `Activity`, `ResetStore` | Admin | `Changed(Effect)`, `Activity(..)` |

Events: `Ask(Question)`, `Withdrawn(id)`, `InUse(Vec<Use>)` (Prompter, and Admin
for InUse), `Revoked{app, permission, instances}` (Gate), `Detach(folder)` and
`Close` (the app's launcher), `Changed` (Admin).

Permissions are the strings `camera`, `microphone`, `screen`, `clipboard`,
`network`, `input`, `location`, `notifications`, `files:<folder>`.
`Subject` is `Instance(id)` (from a security context), `Pid(pid)` or
`Portal(app_id)` (what xdg-desktop-portal passed; "" is the host).

A gate asks **once per stream or session**, never per frame ("Only this once"
is one `Decision(true)`), sends `InUse` when the stream really starts and stops,
ends it on `Revoked`, and treats a lost connection as "no". A `Check` can wait a
long time, so it must not block an event loop.

## Wiring, per file

### Unit 2: hearth-comp

- `state.rs`: `ClientState` gains `app: Option<(String, String)>` (app id and
  instance id). A `broker: Option<Broker>` field.
- `vkeyboard.rs` `context_created`: copy `context.app_id` and
  `context.instance_id` into the `ClientState` (today only `sandboxed` is set;
  trust these only when `sandbox_engine` is `org.forgeos.touchstone` or
  `org.flatpak`). `trusted` stays as it is.
- New `touchstone.rs`: a non-blocking connection in calloop (`FrameDecoder`);
  sends `Locked` from `lock.rs` on every change and once on connect; on
  `Revoked` ends that client's streams and inhibitors.
- `lock.rs`: call it.
- `capture.rs`: screencopy stays hidden from boxes. Send
  `InUse{Instance|Pid, Screen}` around a capture by any client that isn't the
  shell, so the dot also shows for full-access programs.
- `protocols.rs` / `state.rs`: data control and virtual keyboard stay hidden from
  boxes. So a box can't get `clipboard` or `input` yet; Temper shows "Blocked".
  Opening them per app needs a filter that reads a cached grant; its own unit.
- Rule 3: the question's layer surface (namespace `touchstone-ask`, only from the
  shell's process) is drawn above every layer including fullscreen; while it is
  mapped, drop virtual-keyboard keys and pointer events (`vkeyboard.rs`), and
  XTEST can't reach it (it isn't an X window). Lock surfaces stay above it.
- `sandbox_tests.rs`: a case for app id and instance, and for the question's
  stacking and input.

### Unit 3: hearth-shell (the Prompter) and the lock

- Subscribe; draw `Prompts.dc.html` for `Ask`, take it down on `Withdrawn`.
- Offer exactly `question.terms`. Ignore input for 500 ms (the broker refuses an
  early Allow anyway). Enter and Space on open must not allow; focus starts on
  "Don't allow". Show `app_words` marked as the app's.
- The dot and its list from `InUse`; "Stop" sends
  `Stop{close_app:false}` and words the reply's `Effect` truthfully.
- Send `Answer` with the question's `id` and `nonce`.

### Unit 4: hearth-portal

- `main.rs`: add `org.freedesktop.impl.portal.Access` (camera, microphone,
  location dialogs go through it): map to `Check{Portal(app_id), ..}`, reply
  0 for true, 1 for false. Screenshot: `Check{.., Screen}` when `app_id` isn't
  empty. `InUse` around streams.
- ScreenCast is xdg-desktop-portal-wlr today, whose chooser knows nothing of
  this: hearth-portal needs its own ScreenCast (or a chooser that asks).
- `de/session/portals/forge-portals.conf`, `forge.portal`: name the interfaces.
- FileChooser must be one that fills the document portal for our boxes.
- To check on a real session: that the portal keeps "ask" and doesn't overwrite
  it after an answer, and that pipewire-pulse treats our boxes as Flatpaks.
- Whoever reads the PipeWire graph (hearth-daemon `audio.rs` already watches it)
  should report real camera and microphone use.

### Unit 5: Temper (Admin)

`Permissions.dc.html`. Contained: `Apps` records; Full access: every other
desktop entry, shown without switches. Rows map to `Set`: Files is one switch per
folder; Internet is Always or Never; screen, clipboard, keys offer no Always
(the broker refuses it). Show the `Effect` ("close and reopen to finish").
`store_broken` gets a banner and a "Start over" button (`ResetStore`).
Activity from `Activity`. Flatpaks that were never asked come from
`flatpak list`. `SetFlags` behind "Advanced", with X11 named as no isolation.

### Unit 6: Smelter, Diecast, Weld

- Smelter: write menu entries `Exec=touchstone run /path/to/program` with
  `X-Smelter=1`; show `NewApp.dc.html` before the first start (`SetKind`, `Set`).
  Full access sends the password in `SetKind`; never store it. `Set` works for an
  app not started yet (its id: `launcher::resolve`); add a `touchstone id <file>`
  command so Dart doesn't repeat the hashing. Smelter needs the Admin role.
  Its install-time box stays its own.
- Diecast: `X-Diecast=1` entries; containing the browser needs `userns` and a
  profile inside the box home. Its own unit.
- Weld: full access; nothing to do.

### Unit 7: packaging

- `de/packages`, `tools/install.sh`: install `/usr/bin/touchstone`; depend on
  `bubblewrap xdg-dbus-proxy xdg-desktop-portal`; a systemd user unit
  `touchstone.service` (`ExecStart=/usr/bin/touchstone broker`,
  `Restart=on-failure`) wanted by the Hearth session, started after the bus.
- ISO: the same, and a check that Landlock ABI is at least 6.

### Unit 8: sound, and the leftovers

A playback-only PipeWire socket (security context plus a WirePlumber rule), so
that boxed apps have sound without the microphone. Then `passt` networking, the
per-app clipboard/input gate, and a write-only "save into" folder (a fresh
`~/Videos/<App>`).

## What this can't stop

- **Full-access programs.** They run as the user: they can read and edit the
  store, preload code into Temper or the shell and answer for the user, kill the
  broker, or ignore all of it. The role check only raises the bar.
- **Shared network**: with "Internet" on, a box reaches the local network and
  services listening on this computer. It ends at the next start, not at once.
- **A granted folder** can be filled with things the user later runs outside the
  box (a script, a git hook, a `.desktop` file on the Desktop). Files already
  open stay open after "take back".
- **Microphone** hands over the whole PulseAudio socket today: recording what
  plays, moving streams. And without it a box has **no sound at all**.
- **X11** (off by default) has no isolation: keys and windows of all X programs.
- **GPU** (off by default, so boxed apps render in software) exposes the driver
  and much of `/sys`.
- **userns** (off by default; browsers and Electron need it) exposes far more of
  the kernel. Any kernel or bubblewrap bug is a way out: this is not a VM.
- **Portals** are as trusting as for Flatpak: OpenURI opens host programs, and
  Background or DynamicLauncher can add entries after a dialog.
- **Another sandbox** with its own namespaces can write a `.flatpak-info` naming
  any app and, if a gate asks by pid, get that app's Flatpak grants. Gates should
  prefer the security context.
- **Two copies of one app** share a home; one could race the other's start and
  plant a link where a folder is about to be mounted (links already there are
  removed).
- **An app's own window** can imitate a question. Only the shell's placement and
  look can tell them apart.
- A downloaded file's id follows its contents and path: an update asks again.
  A package that reuses a desktop id inherits what that id was allowed.
- 32-bit programs don't run in a box (the filter kills foreign system calls).

## Not tried here

The real compositor (the tests use a stand-in that implements only security
contexts, and hearth-comp's existing tests cover what it hides), the document
portal, a real sound or camera device, a real password (`unix_chkpwd`), a real
AppImage, a real Flatpak, and any graphical app inside a box.

## Decided in review (2026-12-28)

- **Sound works in every box, playback only.** Recording needs "microphone". So the
  playback-only socket moves up from unit 8 to the units before the first release:
  an app with no sound teaches people to choose Full access.
- **Graphics acceleration is on by default**, with render nodes only (never the
  display nodes), and a switch under Advanced. The driver is a known, named risk.
- **Internet**: boxed apps from Bloomery start with it on, downloaded files with it off.
- Installed pacman apps stay Full access until moved. Agreed.
