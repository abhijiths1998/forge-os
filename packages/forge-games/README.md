# forge-games

The twenty-one games in this repo's `games/`, built from source for Cinder (`apps/cinder`): the ten first ones
(merged in, with their history, from github.com/abhijiths1998/games at `2a19cdc`: Port Calder, Hardlight, Bramble
Bound, Orbit Golf, Prism Smash, Lumen Drift, Relic Runner, Ember Isle, Nova Lancer, Deep Delve) and eleven made here
(Rift Ring, Apex Loop, Quarter Turn, Lantern Watch, Pulse Lanes, Rimfall, Oak Gambit, Quiet Deal, Brass Tilt,
Night Parcel, Twin Wicks). games.json also lists SuperTuxKart, SuperTux and Rocks'n'Diamonds, which are not built
or depended on: Cinder installs Arch's package when asked. Licences: `CREDITS`. Depends on `sdl2`, and `mesa` for the two
OpenGL games.

## What it installs

| Path | What |
|---|---|
| `/usr/lib/forge-games/<name>` | the game binary |
| `/usr/bin/<name>` | a wrapper that sets the window class (below) and execs the binary |
| `/usr/share/applications/<name>.desktop` | from the game's own `.desktop.in`, `Exec=/usr/bin/<name>` |
| `/usr/share/forge-games/games.json` | what the Arcade lists |
| `/usr/share/forge-games/covers/<name>.png` | 640x400 cover art |

The games have no `DESTDIR` or top-level install, and `make PREFIX=$pkgdir/usr
install` would write the build path into `Exec=`. So `build()` runs `make -C`
per game, and `package()` installs the binary itself and runs the `sed` on
`@BIN@` with `/usr/bin/<name>`.  They load no
data files (everything is generated in code), so no wrapper needs a working
directory.

## Desktop files

`Categories=Game;ArcadeGame;` replaces the game's own category, and each file
gets `StartupWMClass=<name>` and `X-Forge-Arcade=true`. Port Calder and
Hardlight also get `X-Forge-Needs-GPU=true` (OpenGL 3.3); the rest are
SDL2 renderer games.

## Window class

The session's game rules (`rules.lua`) match the class names `port-calder`,
`hardlight`, `bramble-bound`, `orbit-golf`, `prism-smash`, `lumen-drift`,
`relic-runner`, `ember-isle`, `nova-lancer` and `deep-delve`. The games call
`SDL_CreateWindow` with a title and set no class, and Arch's `sdl2` is
sdl2-compat on SDL 3, which would otherwise pick its own default. So each
`/usr/bin/<name>` wrapper exports `SDL_APP_ID`, `SDL_VIDEO_WAYLAND_WMCLASS` and
`SDL_VIDEO_X11_WMCLASS` as the game's name. Verified: the wrappers and desktop
files in the container. Not verified: the class under a live Hyprland
(`hyprctl clients`); check that after the first ISO boot.

## Cover art

Every game has `--selftest DIR`, which runs it headless and writes BMP
screenshots of real frames from its own renderer. `build()` runs that with
`SDL_VIDEODRIVER=offscreen`, `SDL_AUDIODRIVER=dummy` and Mesa's llvmpipe
(`LIBGL_ALWAYS_SOFTWARE=1`), in a throwaway `XDG_DATA_HOME`, and ImageMagick
turns one frame per game (named in `_games` in the PKGBUILD) into a 640x400
PNG. The 320x200 games are scaled with a point filter so the pixels stay
square. No network and no GPU after the clone. If a self-test fails, the cover is a plain gradient and the
build says so, rather than failing the ISO.

## games.json

Hand-written (`games.json`, here): the controls come from each README, and
parsing Markdown tables in `build()` would be more fragile than a file the
build checks with `jq`. Fields: `id, name, description, controls [[keys,
action]], needsGpu, exec, cover, highScoreFile` (null when none), plus
`highScoreFormat` (`int` or `table`) and `lowerIsBetter`.

## High scores

| Game | File (under `~/.local/share`, or `XDG_DATA_HOME`) |
|---|---|
| Hardlight | `doomedl/hardlight/best.txt` (first number) |
| Bramble Bound, Orbit Golf, Prism Smash | `doomedl/<name>/best` |
| Lumen Drift | `lumen-drift/best` (no organisation in the path) |
| Relic Runner, Ember Isle, Nova Lancer, Deep Delve | `doomedl/<name>/scores.txt` (`NAME score level`, 8 lines) |
| Rift Ring, Apex Loop, Quarter Turn, Lantern Watch, Pulse Lanes, Rimfall, Oak Gambit, Quiet Deal, Brass Tilt, Night Parcel, Twin Wicks | `doomedl/<name>/scores.txt` (`NAME score level`, 5 lines) |
| Port Calder | none: `doomedl/port-calder/save.txt` is a save game |

Orbit Golf's best round is strokes, so the lowest wins.

## Controllers

`games/common/pad.h` is shared by every game: hot-plug, two pads, stick dead zone, rumble, button names and
pictures per pad, the Forge menu (Start while playing, View/Share/Minus on a title screen) with volume, full screen,
rumble and quit. `games/tests/pad.sh` plays each built game from title to "Quit game" on SDL's virtual pad, and
`games/tests/pad2.sh` checks the second pad. Hide the real devices while they run:
`bwrap --dev-bind / / --tmpfs /dev/input games/tests/pad.sh`. The newer games share `games/common/arcade.h`;
each has `--selftest DIR` (logic checks and a bot).

## Build

    makepkg --nodeps

needs `sdl2`, `mesa`, `gcc`, `make`, `pkgconf`, `imagemagick` and `jq`
installed (the ISO's `apps/build-packages.sh` uses `--nodeps`, so the build
container must have them). The source is `../../games` (or `../games` beside
the copy `apps/build-packages.sh` makes), so the build needs no network.

## Tests

`games/tests/pad.sh`, `games/tests/pad2.sh`, `games/tests/padplay.sh`, `games/tests/selftest.sh`, and
`games/tests/desktop.sh <game>...` (a minute of play in the headless desktop).

For an Arch game, `games/tests/padshim.c` is preloaded into it: it plugs SDL's
virtual pad in, follows a script and saves pictures. A game is listed only if a
script took it from start to quit that way. Tried and left out: Blobby Volley
(menu does not move by pad), Zaz, Armagetron and SlimeVolley (SDL 1.2, no pad
support in the program).
