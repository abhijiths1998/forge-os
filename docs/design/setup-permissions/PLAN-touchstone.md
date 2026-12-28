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

### Unit 2: hearth-comp (built: `permissions.rs`)

- A non-blocking connection to the broker, found again by watching for its
  socket. It sends `Locked`, and `InUse{Pid, Screen}` while a program other than
  the shell and the share producer takes screencopy frames; it
  ends 2 s after the last frame. `Revoked(screen)` fails that connection's frames.
- The question: namespace `touchstone-ask`, mapped only by the shell (paths
  below); anyone else's is closed. It is drawn over everything but
  the lock, takes the pointer and keyboard, ends grabs, and virtual-keyboard keys
  are dropped while it is up.
- **Contract for the shell:** while a `touchstone-ask` surface is larger than
  1x1 it blocks the keyboard. Destroy it (or shrink to 1x1) when there is no
  question.
- **Clipboard:** a box's window is offered it only after the user types into or
  clicks that window, not on getting the keyboard by appearing. Data control
  stays hidden from boxes.

### Additions for the shell (in `touchstone::ipc`, no message removed or renamed)

- `Question.origin`: `Unknown | Package | Flatpak | Website | DownloadedFile |
  DownloadedPackage`, worked out by the broker from what its launcher found,
  never from the app.
- `Question.terms` has no `WhileOpen` when the broker has no instance of the app
  to see close (Flatpaks, portal callers); answering it anyway is refused.
- `Use.ending`: taken back, but no gate has said the stream is over. It stays
  listed until one does (or that gate disconnects, or the app closes).
- The reply to `Stop`, `Set`, `TakeEverything` waits up to 1.5 s for the gate to
  send `InUse{on:false}`: then `Now`, else `NeedsRestart`. Camera and location
  that were allowed, and a Flatpak's microphone, are never watched by anyone, so
  they are always `NeedsRestart`.
- hearth-comp takes `touchstone-ask` only from
  `/usr/lib/hearth/shell/hearth-shell`. A compositor that is not under `/usr` and
  has `FORGE_TEST_INPUT=1` also takes `$HEARTH_SHELL_BIN`.

### Sharing one window or screen (built; the shell's picker is not)

- ScreenCast `Start` sends the gate request `Share{subject, types}` (1 screens,
  2 windows). The broker sends the compositor `ListSources{request, types}`; it
  answers `Sources{request, sources}` within 3 s with `Source{id, window, title,
  app, preview}`. Previews are PNGs (at most 320 px) in a 0700 folder beside the
  socket, taken only now, deleted when the question ends, never given to apps.
- **For the shell and forge-bridge:** a `Question` with `pick` non-empty is a
  picker. Draw each source (title, app, preview), loading previews while the
  question is up. `terms` is `[Once]` only. Sharing sends
  `Choose{question, nonce, source: <id>}` (refused before the 500 ms, as Allow
  is); Don't share sends `Answer{allow: None}`. For the app
  `local.program.hearth-portal` there is no app to name: "What do you want to
  share?". forge-bridge must pass `pick` through and offer `choose`.
- hearth-portal streams what was picked itself (`producer.rs`): for each share
  a process (`hearth-portal cast`), a PipeWire connection, one node and its own
  buffers, never shared by two consumers, so a consumer that stops holds up only
  itself. The process ends with the share and with the portal (its input closes,
  and the kernel kills it when the portal dies), and the picture with it. If no
  buffer comes back for 2 s while someone consumes, it asks for new ones.
- **Who sees the node.** The app gets PipeWire through the portal's
  `OpenPipeWireRemote`, which xdg-desktop-portal limits to that node.
  WirePlumber 0.5.19 then gave such a connection all of PipeWire again (every
  other share included): `session/wireplumber/` keeps the portal's limit, for
  connections that are not a camera's. It is installed for every session.
  A WirePlumber that can't load it starts without it (sound matters more), and
  boxed apps that share then see other shares again.
- hearth-comp: `ext-image-copy-capture` with window and output sources, shown only
  to the shell and `/usr/bin/hearth-portal`. A window is drawn from its own
  surfaces and popups, wherever it is. Frames only when it changes (or into a
  buffer never filled); none while locked. Closing it, or unplugging a shared
  screen, ends the session. The pointer is in the picture only when asked for,
  and for a window only while over it.
- Every share asks, programs of the user's included; without a shell an app gets
  nothing.
- While locked a shared window or screen sends nothing, and goes on after
  unlocking.

### Who may have full access (changed in review)

`Record` keeps `downloaded`, and now `packaged`, `full_approved`,
`risks_approved`. The password is needed when `Record::needs_password()`
(`downloaded || !packaged`), or when there is no record. Only a launch the
launcher resolved as a root-installed package sets `packaged`; records stored
before this count as unknown. Turning X11 or user namespaces on for such an app
takes `SetRisks{app, x11, userns, gpu, password}` (`SetFlags` is refused).
Temper and forge-bridge must use `needs_password()` for their password field.

### Camera and microphone on the dot (built: `media.rs`)

The broker runs `pw-dump --monitor` and counts capture streams that are running
and linked to a microphone or camera, programs with full access included. It
retries (1 to 60 s apart) only while there is no PipeWire. A box's recording is
left to its sound filter. Not seen: a program opening `/dev/video*` or ALSA
itself. A program on PulseAudio's side is named by what it says its pid is.

### Unit 3: hearth-shell (the Prompter) and the lock

- Subscribe; draw `Prompts.dc.html` for `Ask`, take it down on `Withdrawn`.
- Offer exactly `question.terms`. Ignore input for 500 ms (the broker refuses an
  early Allow anyway). Enter and Space on open must not allow; focus starts on
  "Don't allow". Show `app_words` marked as the app's.
- The dot and its list from `InUse`; "Stop" sends
  `Stop{close_app:false}` and words the reply's `Effect` truthfully.
- Send `Answer` with the question's `id` and `nonce`.

### Unit 4: hearth-portal (built: Access, Screenshot, ScreenCast)

- Access: camera and location go to the broker (told apart by the dialog's
  icon); the screenshot dialog is answered yes because Screenshot asks itself;
  everything else, and the host's, goes to the GTK backend. After a camera
  answer the portal store's note is set back to "ask". xdg-desktop-portal 1.22
  has no microphone dialog: the microphone is asked by the box's sound filter.
- Screenshot, PickColor: `Check(screen)`; no broker means no, for an app.
- ScreenCast: `Check(screen)` at every `Start`, then a producer of ours streams
  what was picked (above). `InUse` while the session lives, closed on
  `Revoked`.
- FileChooser is GTK's (`default=gtk`). xdg-desktop-portal registers the file
  with the document portal under the box's id itself:
  `hearth-portal/tests/filechooser.rs` proves it with the installed frontend and
  stand-ins for the dialog and the document portal. The FUSE mount and its view
  inside a box are not tried (no mounting in the build sandbox).
- Still open: whether the portal keeps "ask" for a Flatpak that was never asked
  (needs a real Flatpak).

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

### Unpacked .deb and .rpm (built: `install.rs`, Smelter not yet wired)

`touchstone run <data>/smelter/apps/<id>/root/<program>` boxes the whole
`root`. It must be a real folder under Smelter's apps folder (no link at
`<id>` or `root`, the program inside it, Smelter's folder nowhere a box can
write), else it is refused. The folder is opened once; that descriptor is what
is hashed (names, kinds, run bits, link targets, bytes) and mounted. The id is
`unpacked.<id>.h<hash>`, so any change asks again.

- Smelter writes `Exec=/usr/bin/touchstone run <data>/smelter/apps/<id>/root/<exec>
  -- <args> [%F]` and `manifests/<id>.json` with `name` (the name questions use,
  for AppImages too). `boxable` can include deb and rpm.
- Works: programs expecting `/opt/<name>`, `/usr/share/<name>`,
  `/usr/lib/<name>`, extra programs in `/usr/bin`. The package's `usr` and `opt`
  lie *under* the system's: a file the system also has is the system's.
- Won't work: anything in `/etc` or `/var` (not unpacked), libraries only in a
  folder the loader doesn't search (Debian's `usr/lib/x86_64-linux-gnu`)
  without an rpath or the program's own path setting, setuid helpers, and
  packages that need their own version of a system file. The host's `/opt` and
  `/usr` stay visible as before.

A menu entry that `touchstone run` can't start now says so: one notification
(`busctl`), only when not started from a terminal, at most one per program a
minute and one of any every five seconds, never from inside a box.

### Sound (built: `audio.rs`)

A box never gets the sound server's socket. `touchstone run` serves its own
PulseAudio socket, forwarding an allowlist: the app's own playback always;
recording only after a `Check(microphone)` and never from a speaker's monitor or
another app's stream; no shared memory; routing properties removed. A reply is
read only as the answer to the command sent under its tag (a tag still waiting
is refused), and a microphone taken back while a request is being decided
refuses it. It is sent
`InUse`, and `Revoked` cuts the recording at once (no restart). Native PipeWire
clients and JACK programs get no sound.

Protocol, added without changing any message: a launcher may `Check` and `InUse`
its own box's instance; it receives `Revoked` for the microphone; a gate's
`InUse{Pid}` for a host program is filed under `local.program.<name>`.

### What a box may say on the bus

`--talk` opens every object of whoever serves a name, so notifications are
`--call` rules for the four methods, with no broadcasts, and hearth-daemon
serves them from a connection with nothing else on it. A boxed app (known by the
`.flatpak-info` of its bus proxy) may replace or close only its own, and
`ActionInvoked` and `NotificationClosed` go to the sender alone.
Descriptors the launcher was handed are closed for the box, the bus proxy and a
full-access start alike.

### Which portals a box may call

No `--talk`: the portals tell sandboxed apps apart, but several act for one
outside its box without asking. `launcher::portal_rules` lists what may be
called; anything else, by any name, is refused by the bus proxy (which applies
the same rules to the portal's unique name, and refuses a call that names no
interface). Answers (`Request.Response`, `ActionInvoked`, `Session.Closed`) are
sent to the box itself and need no rule; the signals sent to all have
`--broadcast` rules: `SettingChanged`, `LowMemoryWarning`, `PropertiesChanged`,
and `NetworkMonitor.changed` with the network.

At `/org/freedesktop/portal/desktop`, whenever the portals are on:

| Interface | Why in |
|---|---|
| FileChooser | The user picks each time. |
| Settings | Read only: colours, fonts. |
| Camera | The portal asks hearth-portal, which asks the broker; its note is set back to "ask". |
| Screenshot (and PickColor) | hearth-portal asks the broker at every call. |
| ScreenCast | hearth-portal asks the broker at every `Start`. |
| MemoryMonitor, PowerProfileMonitor | A warning and a setting to read. |
| `Request.Close`, `Session.Close` (below that path) | Ending its own requests and sessions. |
| `Properties.Get`/`GetAll`, `Introspect` | Versions and what exists; apps' D-Bus libraries need them. |

With "Internet" only: **OpenURI** (all of it: a web address or a local HTML
file opened in the user's browser sends data as well as a socket does),
NetworkMonitor (`CanReach` connects from the host), ProxyResolver (looks up the
address it is given). With "Notifications" only: **Notification**.

Documents and FileTransfer (name `org.freedesktop.portal.Documents`): in. The
document portal gives a sandboxed caller only its own files and those it may
already open.

Out:

| Interface | Why |
|---|---|
| RemoteDesktop, InputCapture, GlobalShortcuts, Clipboard | Types, takes input or reads the clipboard; no backend here asks the broker. |
| Background, DynamicLauncher | Leaves something that starts outside the box, later. |
| Email | Hands a message, attachments included, to a mail program or a web mail address outside. |
| Print | Sends to any printer; that the dialog comes up every time was not shown. |
| Location | The portal remembers the answer and doesn't ask again; hearth-portal doesn't reset it. |
| Secret | Harmless to others, but Forge configures no backend for it. |
| Trash | Not needed: a box can delete what it may write to. |
| Account | Not needed to work; gives the user's name. |
| Inhibit | Keeps the screen from locking without asking; Forge has no backend for it. |
| Wallpaper, Usb, GameMode, Realtime, Flatpak, host Registry, anything unknown | Not needed to work. |

A grant changed while the app runs: the rules are fixed when the box starts, as
its network is, so OpenURI goes away (or appears) at the next start, and Temper
says "close and reopen". Taking notifications away also sets the portal's note
to "no" at once.

The document portal is started (`GetMountPoint`) before the box is built: right
after logging in nothing may have, and a mount made later never reaches the box.

**Notifications through the portal** reach hearth-daemon from
xdg-desktop-portal-gtk, saying whom for in `desktop-entry`. From that program
only (by its path), and for an id that is a box's (`file.`/`unpacked.` ids, or a
box running now), it counts as the box's: no paths, name and icon by identity.
A box cannot set the hint (the portal passes no unknown keys on, and the backend
writes it from the box's own id). Host apps through the portal have no such id
and are shown as before. A host app sharing its id with a box that is running
is taken for the box.

### A shell that restarts

Open questions wait 15 s (`GRACE_MS`) for a trusted prompter to come back and
are then asked again with a new nonce and arming time. The lock refuses at
once; so does running out of the grace (nothing is remembered against the app).
New questions meanwhile are refused.

### Forgetting a removed app

`Forget { app }` (admin) drops the record and grants and sets the portal
store's answers back to "ask"; the log stays. It is refused while a box of the
app runs (a full-access program can't be seen to run). The reply's `data_kept`
names the box's home folder, which is not deleted.

### Full access for an unpacked .deb or .rpm

`bwrap --dev-bind / /` with the package's `usr` and `opt` overlaid under the
system's: the user's whole home, devices, network and session, not a box. The
one difference from an ordinary program: it can't gain rights (no sudo or
pkexec inside). Words for the sheet and Temper:

- choice: "Full access" / "Runs outside the box, as you. Needs your password."
- warning: "{name} could do anything you can" / "Read and delete your files,
  use your camera, microphone and screen, see passwords you copy, and use the
  internet. You can put it back in its box later, but
  that can't undo what it did."
- added for an unpacked package: "Anything in it that asks for the
  administrator password will not work."

### Later

`passt` networking, the per-app clipboard and input gate, a write-only "save
into" folder (a fresh `~/Videos/<App>`).

## What this can't stop

- **Full-access programs.** They run as the user: they can read and edit the
  store, preload code into Temper or the shell and answer for the user, kill the
  broker, or ignore all of it. The role check only raises the bar.
- **A shared screen, to a full-access program**: it can reach PipeWire itself
  and watch another program's share while it runs, or run its own copy of the
  portal. Only boxed apps are held to their own share.
- **Shared network**: with "Internet" on, a box reaches the local network and
  services listening on this computer. It ends at the next start, not at once.
- **A granted folder** can be filled with things the user later runs outside the
  box (a script, a git hook, a `.desktop` file on the Desktop). Files already
  open stay open after "take back".
- **Sound** goes through our filter, which is new code parsing what a box
  sends; a hole in it is a hole to the sound server. A box can make noise at any
  volume of its own stream.
- **Clipboard:** a box's window the user has typed into or clicked can read and
  set the clipboard, as any focused window can.
- **X11** (off by default) has no isolation from the other X programs. An app
  given X11 can read their keys and capture their windows, type and click in
  them (XTEST; in an X11 terminal: run commands as the user), and take the X
  keyboard focus from them while one of them has the keyboard. It can read what
  another X program put on the clipboard at any time, as that never passes the
  compositor, and the session's clipboard whenever an X11 window has the
  keyboard (a box's only once typed into or clicked): who asks is not passed
  to the compositor, and would be only a window id the asker chose. It can set
  the clipboard at any time. Temper says this where X11 is turned on
  (`_x11Risk`).
  The compositor does treat its windows as that box's: by the process that
  connected to XWayland (XRes) and the `.flatpak-info` of the box it is in. So
  they stay behind, hold the screen awake and hold the keys as a box's Wayland
  windows do, their menus go over others only while the box is in front, their
  own window has the clipboard only once typed into or clicked, and the shell
  names them by identity. A process that can't be looked at counts as boxed. One
  gap: a box that hands the connection to a child and lets the connecting
  process end is named by whatever has that process number when the window is
  first shown.
- **GPU** (on by default, render and compute nodes only) exposes the driver,
  with it the card's identifiers, and a few files of `/sys`.
- **userns** (off by default; browsers and Electron need it) exposes far more of
  the kernel. Any kernel or bubblewrap bug is a way out: this is not a VM.
- **OpenURI with "Internet" on** opens host programs with what the box sends.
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

`crates/touchstone/tests/rig.sh` runs the real compositor, shell, broker and a
boxed Flutter app (Etch) in a headless weston with a private PipeWire, and
`rig_ask.sh` the shell's question there (held key, keys that answer, lock). Not tried:
a real session, a share in one (the headless rigs
`hearth-portal/tests/rig_{share,cast,prospector}.sh` only),
the document portal, a real sound or camera device, a real password
(`unix_chkpwd`), a real AppImage, a real Flatpak.

## Decided in review (2026-12-28)

- **Sound works in every box, playback only.** Recording needs "microphone". So the
  playback-only socket moves up from unit 8 to the units before the first release:
  an app with no sound teaches people to choose Full access.
- **Graphics acceleration is on by default**, with render nodes only (never the
  display nodes), and a switch under Advanced. The driver is a known, named risk.
- **Internet**: boxed apps from Bloomery start with it on, downloaded files with it off.
- Installed pacman apps stay Full access until moved. Agreed.
