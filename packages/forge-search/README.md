# forge-search: SearXNG, built into Forge OS

[SearXNG](https://docs.searxng.org/) asks several search engines and puts their
answers together. Striker starts it for "Built in" web search
(`apps/striker/docs/SEARXNG.md`), in a box, on a socket file, and stops it again.
Nothing here starts by itself: no service, no port, no root.

- `PKGBUILD` pins one commit of SearXNG and its SHA-256. A new commit is a
  reviewed change: put it and the new sum in the PKGBUILD and NOTICE, check
  that the patch still applies, and search once.
- `valkey-optional.patch`: the one change to SearXNG.
- `settings.yml`: Forge's settings (JSON only; a short list of engines).
- `forge-search`: what Striker runs. It wants `SEARXNG_BIND_ADDRESS`
  (`unix:///path`) and `SEARXNG_SECRET` in the environment.

SearXNG is AGPL-3.0-or-later; licence, credit, the patch and the source's
address are installed in `/usr/share/licenses/forge-search/`.
