# SearXNG, built in

The user, 2027-01-01: "i want web search searxng - it should be built in", for 2.1.1.
Until now Striker could only use a SearXNG the user runs. Now it comes with Forge
OS: turning web search on is all there is to do. Docker is not used.

SearXNG is a Python program (AGPL-3.0-or-later). "No Python in the product" is about
our own code: this is a separate program, unchanged but for one patch, as llama.cpp is.

## The package: `packages/forge-search`

- SearXNG at one pinned commit, fetched as an archive with its SHA-256 in the
  PKGBUILD. A new commit is a reviewed change; nothing updates itself.
- Installed under `/usr/lib/forge-search`, its modules compiled at build time. No
  pip, no venv, nothing fetched while building but the archive. Dependencies are
  Arch packages (`extra`): python-flask, -flask-babel, -babel, -jinja, -lxml,
  -pygments, -dateutil, -yaml, -curl_cffi, -markdown-it-py, -msgspec, -typer,
  -isodate, -whitenoise, -certifi, -typing_extensions.
- Only the `valkey` client isn't in Arch. It is used for a database we don't have:
  one small patch makes its import optional.
- Licence, credit, the patch and the address of the source are installed with it.
- `striker` depends on it, so it is there on new and updated computers alike.

## Running it: Striker, only when needed

- Started at the first search (or "Try it") while web search is on and the source is
  "Built in"; stopped after 5 minutes without a search, when a game starts, when web
  search is turned off and when Striker ends. Never at login, no service, no root.
- It listens on a socket file only its user can reach
  (`$XDG_RUNTIME_DIR/striker/`, folder 0700), not on a port: other users and web
  pages can't ask it anything. If it can only do ports, stop and report.
- In a bubblewrap box as the model's engine is (`forge-engine`), with the network
  but without the home folder: read-only `/usr`, certificates, resolver files, an
  empty `/tmp`, nothing of the user's environment. Limits on memory and processes.
- It starts no service and needs no Python of ours: SearXNG's own server takes
  `unix:///path` as the address to listen on.
- Limits in the box are `prlimit`'s: 1 GB of data a process, 256 processes and
  threads.
- Settings are ours and read-only: JSON only, no limiter, image proxy, autocomplete,
  metrics, plugins or public pages; a new random secret at each start; no logs with
  the words of a search.
- Engines: a short list that works without an account, each with a short timeout, so
  that one that blocks us doesn't hold up the rest. Wikipedia is among them:
  google cse, duckduckgo, bing, brave, wikipedia (measured 1 Jan 2027 from a
  home address: google, startpage, qwant and yep refused; brave said too many
  requests there).
- Ready or failed within 15 seconds, and said in words. Stop ends a start as well.

## In Striker

- A fourth source, `builtin`, first in the list and the default. Someone who chose
  another source keeps it. Web search itself stays off until the user turns it on.
- Words: "Built in", "SearXNG on this computer. Asks several search engines for you."
  The place a search goes to is named as what it is: "Searches through SearXNG on
  this computer, which asks Google, Wikipedia and others". It must never read as if
  the words stayed on the computer.
- All rules of WEBSEARCH.md hold: marks, clicks, limits, results as data.
- The model searches by itself when a question needs it, and while web search
  is off it may offer to turn it on (WEBSEARCH.md, "The model decides"). The
  built-in search starts only after that yes, at the first search.
- No engine answered: say which refused and offer the other sources.

## Tests

With a fake program in SearXNG's place: start once for two searches, idle stop, stop
while starting, a crash, never ready, a game, nothing left running, the box sees no
home folder and no user environment, the socket's rights, the source kept on update.
With the real one, once: start time, memory, a search, which engines answered.
