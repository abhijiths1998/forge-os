# Firesteel

The command bar: a Forge Glass card (Flutter UI, GTK runner) that
finds apps, files (Forge Mind, else file names under home), Forge actions (theme, tiling, thermal profiles,
updates) and power actions, does quick maths, and runs commands.

| Type | Does |
|---|---|
| an app name, generic name or keyword | launch it |
| `2*(3+4)`, `sqrt(2)`, `pi/4` | maths; Enter copies the result |
| `dark`, `tiling`, `cool`, `update` | Forge actions |
| `lock`, `sleep`, `restart` | power actions |
| `install <pkg>` | find it in Bloomery (or `forge install` without it) |
| `the pdf from march`, `screenshots last week` | files, from Forge Mind; a request of three or more words gets a second look from its local model, when there is one |
| `> command` | run it in the terminal |
| `? words`, or any URL | web search / open the page |

Nothing starts it at login, and Super+Space is the shell's own search:
run `firesteel`. Running it again toggles the window. A minute after the
window is hidden it quits, unless it is opened again first, so it costs no
memory while unused. `firesteel --background` loads it hidden, with the
same minute. The window is translucent: a layer-shell surface (namespace
`firesteel`) centred a fifth of the way down the screen. Escape closes it.

Build: `flutter build linux --release` (the bundle is in
`build/linux/x64/release/bundle/`). `FORGE_LAUNCHER_QUERY=text` pre-fills the
search on start, for testing.
