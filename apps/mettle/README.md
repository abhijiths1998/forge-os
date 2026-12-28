# Mettle

The models of Forge's AI assistant: No model, Medium or Large. Get one, use
one you already have, switch, move it to another drive, check its files,
remove it. It also says whether a model is loaded, can stop it and measures
its speed. Talking to the assistant is Striker's.

Everything it does goes through two programs, so it has no downloader or
engine of its own:

- `forge-assistant` (package forge-groups): check, install, use, switch, move,
  verify, idle, status, pause, resume, cancel, remove. Downloads run in a user
  unit, so they go on when the window is closed.
- `striker engine status|stop|speed` (`apps/striker/docs/COLIBRI.md`).

`flutter test` runs the window against pretend programs.
