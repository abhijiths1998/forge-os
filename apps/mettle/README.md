# Mettle

The models of Forge's AI assistant. It lists what `models.json` offers, the
suggested one first, with how each would run on this computer, and "No model".
Get one, use one you already have, switch, move it to another drive, check its
files, remove it. It also says whether a model is loaded, can stop it and
measures its speed. Talking to the assistant is Striker's. The two colibri
models of before (Medium and Large) are shown only where they are installed.

Suggested is the default of `models.json` if this computer runs it well enough,
else the best listed one that it does, else no model.

Everything it does goes through three programs, so it has no downloader or
engine of its own:

- `forge-assistant` (package forge-groups): check, install, use, switch, move,
  verify, idle, status, pause, resume, cancel, remove. Downloads run in a user
  unit, so they go on when the window is closed.
- `forge-models fit --json` (`de/crates/forge-models`, in this package): how
  each model would run here. Without it the list shows with no fit words.
- `striker engine status|stop|speed` (`apps/striker/docs/COLIBRI.md`).

`flutter test` runs the window against pretend programs.

## All models

Under the recommended few is a table of the models of `library.json`, as
`forge-models` reports them for this computer: fit ("Runs well", "Runs
slowly", "Too big"), name and quantisation, memory, size, context, speed and
score. A heading sorts (again for the other way), the field searches, the
buttons filter by use or show only what runs here. Only the rows in view are
built. A row opens its details, with its page in the browser and Download.
None of these are tested by Forge.
