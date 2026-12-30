# Rules for every agent on Forge OS 2.0

- Work only in `/home/doomedl/Projects/forge-os-de/de/target/wt-2.0` (branch rc, the next release; docs/ROADMAP.md says what goes on stable, rc and beta) and only in the files your brief gives you. Several agents share this tree: never touch, revert, format or "fix" files that aren't yours. The main checkout belongs to other sessions.
- No commits, pushes, installs, sudo or git stash. Read `docs/FORGE-2.0.md` for names and app ids.
- Run every build, test and app through `~/.local/share/forge-sandbox/safe <cmd>`: it caps all agents together at 5 CPU threads and 7 GB of memory. If a build is killed for memory, run it again with fewer jobs; never go around the wrapper.
- `/tmp` is RAM and nearly full: build inside your app's own `build/` folder and set `TMPDIR` to `de/target/tmp-<yourapp>` (create it; remove it when done).
- Never touch the user's live desktop, clipboard, microphone, keyring, browser profile or personal files, and never screenshot their screen. See your work with `de/tools/shot.sh` (private headless desktop). The binaries it needs may have to be built here first; reuse them if another agent already built them.
- Only stop processes you started.
- Commands should finish in about a minute where possible: split independent parts and run them side by side. Don't skip tests to save time.
- New apps are Flutter on `apps/forge_ui` in the Still Water look (`de/docs/design/still-water/`; the pictures win over the text), laid out like `apps/daymark` or, for layer-shell overlays, `apps/hallmark`: lib/, linux/, data/ (.desktop, icon), test/, PKGBUILD, README.md. App id `org.forgeos.<name>`, command and package `<name>`. Light and dark both work, everything works from the keyboard, respects reduced motion.
- Look at your own screenshots and improve them at least three times before saying it is done.
- Report plainly what was not tested. Never claim something you did not see work.
- One look for the whole system (the user, 2026-12-28): every app takes its colours, type, glass, corners and motion from `forge_ui` (`ForgePalette.current()`, `StillWater`) and follows theme.json live. No colour literals in an app's `lib/`, no theme of its own. Pictures in at least a dark and a light theme and with another accent.
