#!/usr/bin/env bash
# A soak test of ForgeDE: a nested session of its own (tools/shot.sh: own HOME,
# config, runtime dir and bus) is driven at random for a long time and watched.
#
#   tools/soak.sh [--minutes 120] [--seed N] [--out DIR]
#
# Cycles of random actions (windows opened, dragged, resized, snapped, tiled,
# minimised, maximised, closed and killed; workspaces; every shell surface;
# lock and unlock; notifications; mode, accent, wallpaper, scale, screen size,
# unplugging; the shell killed now and then), each followed by a rest: all
# closed, then the desktop must be still and is measured.
#
# It fails (exit 1, the reason and the logs kept) on: a crash or panic; the
# compositor or daemon not answering within 5 s, or the watchdog firing; the
# shell not answering; a lock that doesn't open; a desktop left alone that
# goes on drawing; or memory, GPU memory, file descriptors or threads that
# keep growing. Growth is judged between rests, so every sample is of the same
# empty desktop: the median of the last third of a process's samples against
# the first third, after two cycles of warm-up (see LIMITS below).
#
# Needs a release build (cargo, shell) and the apps built. The lock is tested
# with a stand-in password, on a debug build with fake-auth that this makes;
# the real PAM path is not covered, nor are the real screen and input drivers.
#
# A second check, for leaks too slow for that: the slope over the last half of
# a process's rests (see SLOPES below). Memory at rest was flat after the
# first minutes when each kind of action was repeated 100 times (compositor:
# 61 MB in use after start, 65 after the first lock loads its fonts; about
# 17 MB anonymous, no more once big blocks were no longer kept in arenas).
#
# Big blocks of the compositor are traced (soak-big.c). NVIDIA's driver keeps
# up to a few full-screen buffers of its own, made inside eglSwapBuffers for
# the nested window; the real screen path (GBM and DRM) never calls that. Those
# blocks, and only those, are left out of the slopes, by their backtrace. They
# are still in the RSS that is judged, and are listed in the summary.
#
# SOAK_FAULT=kill-daemon|leak|slow-leak|stuck|ticking makes a fault on
# purpose, to show that it is caught (slow-leak: 16 KB a second inside the
# compositor, which only the slope sees). SOAK_ACTIONS sets the actions in a cycle (default 30).
# SOAK_MOTION sets theme.json's window motion (MOTION.md) for the whole run.
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
minutes=120 seed=$((RANDOM * 32768 + RANDOM)) out=""
while (($#)); do
    case $1 in
    --minutes | --seed | --out)
        (($# > 1)) || { echo "soak.sh: $1 needs a value" >&2; exit 2; }
        case $1 in
        --minutes) minutes=$2 ;;
        --seed) seed=$2 ;;
        --out) out=$2 ;;
        esac
        shift
        ;;
    -h | --help) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "soak.sh: unknown option $1 (--help)" >&2; exit 2 ;;
    esac
    shift
done
out=$(realpath -m "${out:-$D/target/soak/$(date +%Y%m%d-%H%M%S)-$seed}")
mkdir -p "$out" || exit 2

die() { echo "soak.sh: $*" >&2; exit 2; }
for b in forge-daemon forgectl; do [[ -x $D/target/release/$b ]] || die "$b is missing: cargo build --release"; done
command -v notify-send >/dev/null || die "notify-send is not installed"
echo "building the compositor with the stand-in password..."
(cd "$D" && CARGO_TARGET_DIR="$D/target/fake" CARGO_PROFILE_DEV_OPT_LEVEL=3 cargo build -q -p forge-comp --features fake-auth) \
    >"$out/build.log" 2>&1 || die "the fake-auth build failed ($out/build.log)"
# shot.sh takes its binaries from $CARGO_TARGET_DIR/release.
bin=$D/target/soak/bin/release
mkdir -p "$bin"
for b in forge-daemon forgectl forge-fetch; do ln -sfn "$D/target/release/$b" "$bin/$b"; done
ln -sfn "$D/target/fake/debug/forge-comp" "$bin/forge-comp"

[[ ${SOAK_FAULT:-} == slow-leak ]] && SOAK_COMP_ENV=FORGE_TEST_LEAK_KB=16

cc -O1 -shared -fPIC -o "$out/soak-big.so" "$D/tools/soak-big.c" || die "soak-big.c didn't build"
: >"$out/big.log"

echo "starting the rig..."
CARGO_TARGET_DIR=${bin%/release} "$D/tools/shot.sh" --keep --new-user --notifications --env FORGE_FRAME_STATS=1 --env FORGE_MEM_STATS=2 \
    --env "LD_PRELOAD=$out/soak-big.so" --env "BIG_LOG=$out/big.log" \
    ${SOAK_COMP_ENV:+--env "$SOAK_COMP_ENV"} \
    --wait 8 --out "$out/start.png" >"$out/rig.log" 2>&1 || { tail -n 30 "$out/rig.log" >&2; die "the rig didn't start"; }
W=$(sed -n 's/^stop it with: .* --stop //p' "$out/rig.log")
[[ -n $W && -f $W/shot-run ]] || die "no rig folder"

# SOAK_MOTION='{"open": "random", …}': theme.json's window motion, all through.
theme=$W/config/forge/theme.json
if [[ -n ${SOAK_MOTION:-} ]]; then
    python3 -I - "$theme" "$SOAK_MOTION" <<'EOF' || die "SOAK_MOTION"
import json, os, pathlib, sys
f = pathlib.Path(sys.argv[1])
theme = json.loads(f.read_text()) if f.exists() else {}
theme["motion"] = json.loads(sys.argv[2])
f.with_suffix(".new").write_text(json.dumps(theme))
os.replace(f.with_suffix(".new"), f)
EOF
fi

stop() {
    local f
    for f in "$W"/*.log; do [[ -f $f ]] && cp "$f" "$out/"; done
    [[ -f $theme ]] && cp "$theme" "$out/theme-end.json"
    "$D/tools/shot.sh" --stop "$W"
}
trap stop EXIT
trap 'exit 130' INT TERM

echo "seed $seed, $minutes minutes; results in $out"
python3 -I - "$D" "$W" "$out" "$minutes" "$seed" <<'EOF'
import csv, os, random, re, signal, statistics, subprocess, sys, time

D, W, OUT, MINUTES, SEED = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4]), int(sys.argv[5])
FAULT = os.environ.get("SOAK_FAULT", "")
ACTIONS = int(os.environ.get("SOAK_ACTIONS", "30"))
# The most a process may have grown by (last third against first third) before
# it counts as a leak. Both the amount and the share must be passed for memory.
#                 RSS MB, RSS share, fds, threads, GPU MB
# The shell's RSS is judged on its floor over all samples, busy ones too:
# Flutter's collector swings it between 310 and 475 MB, but it comes back to
# about 310 in all 24 long lives seen, the floor rising 12 MB at most; a leak
# lifts the floor. RSS and anonymous memory include what is swapped out.
LIMITS = {"comp": (60, 0.15, 24, 6, 150),
          "shell": (30, 0.05, 40, 12, 200),
          "daemon": (30, 0.20, 16, 6, 0),
          "leaker": (60, 0.15, 24, 6, 0)}
# The slope (Theil-Sen: the median of all pairs' slopes, so one odd sample
# doesn't move it) over the last half of the rests: MB an hour that is a leak,
# and the rise over that half below which it is noise. "used" is the
# allocator's count of memory in use (compositor only), "anon" the process's
# anonymous memory, which also sees what the allocator keeps. The shell is
# left out: Flutter's collector moves it by 100 MB. It fails only if each
# quarter of that half climbs too, at half the limit: a one-off of 8 MB
# (the NVIDIA driver's own buffer for the nested window's swaps, seen once in
# a run) must not read as a leak.
#          MB/hour, noise MB
SLOPES = {("comp", "used_mb"): (6, 3), ("comp", "anon_mb"): (15, 8), ("daemon", "anon_mb"): (15, 8)}
SLOPE_RESTS = 6     # in the last half, to judge
SLOPE_SPAN = 300    # seconds they must cover
WARMUP = 2          # rests of a process before it is judged
ENOUGH = 4          # rests after the warm-up needed to judge
FLOOR_ENOUGH = 20   # samples needed to judge a floor
MAX_CORES = 1.7     # average; it slows down above this
rng = random.Random(SEED)
start = time.time()

class Fail(Exception):
    pass

def procs():
    """This rig's processes, pid to name. Nothing else is ever touched."""
    want = f"FORGE_SHOT_ID={W}".encode()
    found = {}
    for p in os.listdir("/proc"):
        if not p.isdigit() or int(p) == os.getpid():
            continue
        try:
            if want in open(f"/proc/{p}/environ", "rb").read().split(b"\0"):
                found[int(p)] = open(f"/proc/{p}/comm").read().strip()
        except OSError:
            pass
    return found

def alive(pid):
    try:
        return open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[0] not in "ZX"
    except OSError:
        return False

def one(name):
    pids = sorted(p for p, n in procs().items() if n == name and alive(p))
    if not pids:
        raise Fail(f"{name} is not running")
    return pids[0]

comp = int(open(f"{W}/comp.pid").read())
shell = one("forge-shell")
daemon = one("forge-daemon")
# The environment the shell was given is the session's.
ENV = dict(e.split("=", 1) for e in open(f"/proc/{shell}/environ").read().split("\0") if "=" in e)
for key in ("HOME", "XDG_CONFIG_HOME", "XDG_RUNTIME_DIR", "FORGE_CONFIG", "FORGE_SOCK", "FORGE_DAEMON_SOCK"):
    if not ENV.get(key, "").startswith(W + "/"):
        sys.exit(f"soak.sh: refusing to run: {key}={ENV.get(key)!r} is not inside the rig {W}")
if os.readlink(f"/proc/{comp}/exe") != os.path.realpath(f"{D}/target/fake/debug/forge-comp"):
    sys.exit("soak.sh: refusing to run: the compositor is not the fake-auth build")
CONFIG = ENV["FORGE_CONFIG"]
actions_log = open(f"{OUT}/actions.log", "w", buffering=1)

def note(what):
    actions_log.write(f"{time.time() - start:8.1f} {what}\n")

def ctl(*args, check=False):
    """forgectl, with a deadline: no answer in time is a stuck loop."""
    try:
        r = subprocess.run([f"{D}/target/release/forgectl", *map(str, args)], env=ENV, capture_output=True, text=True, timeout=5)
    except subprocess.TimeoutExpired:
        raise Fail(f"forgectl {' '.join(map(str, args))}: no answer in 5 s (stuck)")
    if check and r.returncode:
        raise Fail(f"forgectl {' '.join(map(str, args))}: {r.stderr.strip()}")
    return r.stdout

def state():
    text = ctl("state", check=True)
    windows = []
    for m in re.finditer(r"^  \[(\d+)\] ws(\d+) (\S+) — (.*)$", text, re.M):
        windows.append({"id": int(m[1]), "ws": int(m[2]), "app": m[3], "flags": m[4]})
    o = re.search(r"^output \S+: (\d+)x(\d+)@\S+ at \S+ scale ([\d.]+)", text, re.M)
    screen = (int(int(o[1]) / float(o[3])), int(int(o[2]) / float(o[3]))) if o else None
    return {"windows": windows, "locked": "[locked]" in text, "screen": screen, "text": text}

comp_log = open(f"{W}/comp.log", errors="replace")
frames = 0

def count_frames():
    global frames
    frames += len(re.findall(r" frame [0-9.]+ ms", comp_log.read()))
    return frames

def check():
    """Everything that must be so at any time."""
    for name, pid in (("the compositor", comp), ("forge-daemon", daemon), ("forge-shell", shell)):
        if not alive(pid):
            raise Fail(f"{name} died")
    for log in ("comp", "daemon", "shell"):
        try:
            with open(f"{W}/{log}.log", errors="replace") as f:
                f.seek(seen.get(log, 0))
                text = f.read()
                seen[log] = f.tell()
        except OSError:
            continue
        m = re.search(r"^.*(panicked at|event loop stuck|SIGSEGV|Unhandled Exception|Failed assertion).*$", text, re.M)
        if m:
            raise Fail(f"{log}.log: {m[0][:300]}")

seen = {}

# --- actions -----------------------------------------------------------------

SUPER, ALT, CTRL, ESC, TAB, ENTER, DEL = 125, 56, 29, 1, 15, 28, 111
APPS = ["files", "notes", "calendar", "themes", "thermal", "store", "terminal"]
binaries = {a: f"{D}/../apps/forge-{a}/build/linux/x64/release/bundle/forge-{a}" for a in APPS}
binaries["terminal"] = f"{D}/../apps/forge-terminal/build/forge-terminal"
APPS = [a for a in APPS if os.access(binaries[a], os.X_OK)]
if len(APPS) < 3:
    sys.exit("soak.sh: build the apps first (flutter build linux --release in apps/forge-*)")
LAUNCHER = f"{D}/../apps/forge-launcher/build/linux/x64/release/bundle/forge-launcher"
WALLPAPERS = sorted(os.path.join(p, f) for p, _, fs in os.walk(f"{D}/session/wallpapers") for f in fs if f.endswith((".png", ".jpg")))

def pause(low=0.5, high=1.2):
    time.sleep(rng.uniform(low, high))

def key(*codes):
    ctl("test", "key", "+".join(map(str, codes)))

def point(x, y):
    ctl("test", "pointer", int(x), int(y))

def screen():
    return state()["screen"] or (1920, 1080)

def drag(a, b, steps=8):
    point(*a)
    ctl("test", "button", "press")
    for i in range(1, steps + 1):
        point(a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps)
        time.sleep(0.03)
    ctl("test", "button", "release")

def pick(minimised=True):
    w = [w for w in state()["windows"] if minimised or "minimized" not in w["flags"]]
    return rng.choice(w)["id"] if w else None

def open_app():
    if len(state()["windows"]) >= 4:
        return close_window()
    app = rng.choice(APPS)
    ctl("launch", binaries[app])
    time.sleep(2.5)
    return app

def close_window():
    if (w := pick()) is not None:
        ctl("close", w)

def super_drag():
    if pick(False) is None:
        return open_app()
    w, h = screen()
    ctl("test", "hold", SUPER)
    drag((rng.uniform(100, w - 100), rng.uniform(100, h - 120)), (rng.uniform(0, w - 1), rng.uniform(0, h - 1)))
    ctl("test", "let-go", SUPER)

def resize():
    """A window on the left half, then pulled by its right edge and title bar."""
    if (i := pick(False)) is None:
        return open_app()
    ctl("focus", i)
    ctl("snap", "center", i)
    time.sleep(0.5)
    w, h = screen()
    drag((w / 2, 52), (rng.uniform(w * 0.2, w * 0.8), rng.uniform(40, h * 0.5)))
    ctl("snap", "left", i)
    time.sleep(0.5)
    drag((w / 2 - 4, h / 2), (rng.uniform(w * 0.15, w * 0.9), h / 2))

def snap():
    if (i := pick()) is not None:
        ctl("focus", i)
        ctl("snap", rng.choice(["left", "right", "top", "top-left", "top-right", "bottom-left", "bottom-right", "center", "restore"]), i)

def toggle():
    if (i := pick()) is not None:
        ctl(rng.choice(["maximize", "minimize", "fullscreen", "focus"]), i)

def tiling():
    ctl("tiling")

def workspace():
    if rng.random() < 0.3 and (i := pick()) is not None:
        ctl("move-to", rng.randint(1, 4), i)
    ctl("workspace", rng.choice([1, 1, 2, 3, "next", "prev"]))

def surface():
    """Launcher, quick settings, notifications, shortcuts, widgets, power menu, switcher."""
    chord = rng.choice([(SUPER, 57), (SUPER,), (SUPER, 30), (SUPER, 49), (SUPER, 37), (SUPER, 32), (CTRL, ALT, DEL), "switcher"])
    if chord == "switcher":
        ctl("test", "hold", ALT)
        for _ in range(rng.randint(1, 3)):
            key(TAB)
            pause(0.1, 0.3)
        ctl("test", "let-go", ALT)
        return "switcher"
    key(*chord)
    pause(0.8, 1.5)
    if chord == (SUPER, 57):
        for code in rng.sample([33, 23, 38, 20, 49, 24], rng.randint(0, 3)):
            key(code)
            time.sleep(0.1)
    if rng.random() < 0.5:
        key(ESC)
    else:
        key(*chord)
    time.sleep(0.4)
    key(ESC)
    return chord

def type_password(word):
    for c in word:
        key({"f": 33, "o": 24, "r": 19, "g": 34, "e": 18, "w": 17, "n": 49}[c])
        time.sleep(0.05)
    key(ENTER)

def lock():
    ctl("lock")
    time.sleep(1.2)
    if not state()["locked"]:
        raise Fail("asked to lock, and it didn't")
    if rng.random() < 0.3:
        type_password("wrong")
        time.sleep(2)
        if not state()["locked"]:
            raise Fail("a wrong password opened the lock")
    unlock()

def unlock():
    for _ in range(3):
        key(ESC)
        type_password("forge")
        for _ in range(40):
            time.sleep(0.2)
            if not state()["locked"]:
                return
    raise Fail("the right password doesn't open the lock")

def notify():
    for _ in range(rng.randint(1, 3)):
        r = subprocess.run(["notify-send", "-a", "soak", "-t", "3000", f"soak {rng.randint(1, 999)}", "a line of text " * rng.randint(1, 8)], env=ENV, timeout=5, capture_output=True)
        if r.returncode:
            raise Fail(f"notify-send failed: {r.stderr.decode().strip()}")
        time.sleep(0.2)

def set_config(key_, value):
    text = open(CONFIG).read()
    text, n = re.subn(rf"(?m)^{key_} *=.*$", lambda _: f"{key_} = {value}", text, count=1)
    open(CONFIG, "w").write(text)
    ctl("reload")

def look():
    what = rng.choice(["mode", "accent", "wallpaper", "wallpaper"])
    if what == "mode":
        ctl("dark", rng.choice(["on", "off"]))
    elif what == "accent":
        set_config("accent", f'"#{rng.randrange(0x1000000):06X}"')
    else:
        ctl("wallpaper", "set", rng.choice(WALLPAPERS))
    return what

def set_scale(scale):
    text = open(CONFIG).read()
    text = re.sub(r"(?ms)^\[\[outputs\]\].*?(?=^\[|\Z)", "", text)
    text = re.sub(r"(?m)^outputs *=.*\n", "", text)
    open(CONFIG, "w").write(f'outputs = [{{ name = "nested", scale = {scale} }}]\n' + text)
    ctl("reload")

def display():
    what = rng.choice(["scale", "size", "unplug"])
    if what == "scale":
        set_scale(rng.choice([1.0, 1.25, 1.5, 2.0]))
    elif what == "size":
        ctl("test", "size", *rng.choice([(1920, 1080), (1366, 768), (2560, 1440), (1280, 800)]))
    else:
        ctl("test", "size", 0, 0)
        pause(1, 3)
        ctl("test", "size", 1920, 1080)
    time.sleep(1)
    return what

def kill_client():
    victims = [p for p, n in procs().items() if n.startswith("forge-") and p not in (comp, shell, daemon) and not n.startswith(("forge-comp", "forge-shell", "forge-daemon"))]
    if not victims:
        return open_app()
    os.kill(rng.choice(victims), signal.SIGKILL)

def kill_shell():
    """As systemd would have it: killed, and started again a second later."""
    global shell
    os.kill(shell, signal.SIGKILL)
    time.sleep(1)
    env = dict(ENV)
    with open(f"{W}/shell.log", "a") as log:
        child = subprocess.Popen([f"{D}/shell/build/linux/x64/release/bundle/forge-shell"], env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
    shell = child.pid
    time.sleep(4)

WEIGHTED = [(open_app, 14), (close_window, 6), (super_drag, 10), (resize, 5), (snap, 10), (toggle, 10), (tiling, 3),
            (workspace, 8), (surface, 16), (lock, 3), (notify, 6), (look, 5), (display, 4), (kill_client, 3)]

# --- measuring ---------------------------------------------------------------

def gpu_memory():
    """MB per pid, where the driver says."""
    try:
        text = subprocess.run(["nvidia-smi", "pmon", "-c", "1", "-s", "m"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return {}
    rows = (line.split() for line in text.splitlines() if not line.startswith("#"))
    return {int(r[1]): int(r[3]) for r in rows if len(r) > 3 and r[1].isdigit() and r[3].isdigit()}

def swap_buffers():
    """(blocks, MB) alive now that the driver made inside eglSwapBuffers."""
    held, block = {}, None
    with open(f"{OUT}/big.log", errors="replace") as f:
        for line in f:
            if line.startswith("BIG "):
                _, _, at, size, *_ = line.split()
                block = [at, int(size), False]
            elif line.startswith("BIGEND") and block:
                if block[2]:
                    held[block[0]] = block[1]
                block = None
            elif line.startswith("BIGFREE"):
                held.pop(line.split()[1], None)
            elif block and "libnvidia-egl-wayland" in line:
                block[2] = True
    return len(held), sum(held.values()) / (1 << 20)

def measure(pid, gpu):
    status = open(f"/proc/{pid}/status").read()
    get = lambda k: int(re.search(rf"^{k}:\s+(\d+)", status, re.M)[1])
    roll = open(f"/proc/{pid}/smaps_rollup").read()
    swapped = int(re.search(r"(?m)^Swap:\s+(\d+)", roll)[1]) / 1024
    anon = int(re.search(r"(?m)^Anonymous:\s+(\d+)", roll)[1]) / 1024 + swapped
    used = kept = None
    swaps, swap = swap_buffers() if pid == comp else (0, 0.0)
    if pid == comp:
        # The allocator's own count, logged every 2 s (FORGE_MEM_STATS).
        with open(f"{W}/comp.log", errors="replace") as f:
            said = re.findall(r"memory: ([\d.]+) MB in use, ([\d.]+) MB kept", f.read())
        if said:
            used, kept = map(float, said[-1])
    return {"at": time.time(), "anon_mb": anon, "used_mb": used, "kept_mb": kept, "swaps": swaps, "swap_mb": swap, "rss_mb": get("VmRSS") / 1024 + swapped, "fds": len(os.listdir(f"/proc/{pid}/fd")), "threads": get("Threads"), "gpu_mb": gpu.get(pid)}

cgroup = "/sys/fs/cgroup" + open("/proc/self/cgroup").read().strip().split(":", 2)[2] + "/cpu.stat"

def cpu_seconds():
    try:
        return int(re.search(r"usage_usec (\d+)", open(cgroup).read())[1]) / 1e6
    except (OSError, TypeError):
        return 0.0

cpu0 = cpu_seconds()
out_csv = open(f"{OUT}/samples.csv", "w", newline="", buffering=1)
table = csv.writer(out_csv)
table.writerow(["seconds", "cycle", "kind", "process", "pid", "rss_mb", "fds", "threads", "gpu_mb", "windows", "frames", "anon_mb", "used_mb", "kept_mb", "swap_mb"])
rests = {}      # (process, pid) -> rows measured at rest
shell_rss = {}  # pid -> the shell's RSS in every sample
leaker = None
cycle = 0
idle_checks = 0

def sample(kind):
    gpu = gpu_memory()
    watched = [("comp", comp), ("shell", shell), ("daemon", daemon)] + ([("leaker", leaker.pid)] if leaker else [])
    windows = len(state()["windows"])
    for name, pid in watched:
        try:
            m = measure(pid, gpu)
        except (OSError, TypeError):
            raise Fail(f"{name} died")
        table.writerow([round(time.time() - start, 1), cycle, kind, name, pid, round(m["rss_mb"], 1), m["fds"], m["threads"], m["gpu_mb"] if m["gpu_mb"] is not None else "", windows, count_frames(), round(m["anon_mb"], 1), m["used_mb"], m["kept_mb"], round(m["swap_mb"], 1)])
        if name == "shell":
            shell_rss.setdefault(pid, []).append(m["rss_mb"])
        if kind == "rest":
            # What the anonymous memory is in, for when it grows.
            with open(f"{OUT}/maps-{name}.txt", "a") as f:
                f.write(f"== cycle {cycle}\n")
                where = ""
                for line in open(f"/proc/{pid}/smaps"):
                    if re.match(r"[0-9a-f]+-", line):
                        part = line.split(maxsplit=5)
                        where = f"{part[0]} {part[5].strip() if len(part) > 5 else '[anon]'}"
                    elif line.startswith("Anonymous:") and int(line.split()[1]) >= 256:
                        f.write(f"{line.split()[1]} kB {where}\n")
            # What the descriptors are, for when their number grows.
            with open(f"{OUT}/fds-{name}.txt", "a") as f:
                f.write(f"== cycle {cycle}\n")
                for fd in os.listdir(f"/proc/{pid}/fd"):
                    try:
                        f.write(re.sub(r":\[\d+\]", "", os.readlink(f"/proc/{pid}/fd/{fd}")) + "\n")
                    except OSError:
                        pass
            rests.setdefault((name, pid), []).append(m)

def growth(rows, key_):
    """(growth, where it started) from the first third of the rests to the last."""
    values = [r[key_] for r in rows if r[key_] is not None]
    if len(values) < ENOUGH:
        return None
    third = max(2, len(values) // 3)
    first = statistics.median(values[:third])
    return statistics.median(values[-third:]) - first, first

def floor_growth(values):
    """(growth, where it started) from the lowest of the first half to the
    lowest of the last, for memory that swings and comes back."""
    if len(values) < FLOOR_ENOUGH:
        return None
    half = len(values) // 2
    first = min(values[:half])
    return min(values[half:]) - first, first

def theil_sen(points):
    """The median slope of all pairs of (seconds, value), per hour."""
    return statistics.median((b[1] - a[1]) / (b[0] - a[0]) for i, a in enumerate(points) for b in points[i + 1:]) * 3600

def slope(rows, key_):
    """(MB an hour, the rise in MB, the lesser slope of the two quarters)
    over the last half, or None. A step taken once, in the middle, looks
    like a slope to the whole half; a leak climbs in both of its parts."""
    half = [(r["at"], r[key_] - r["swap_mb"]) for r in rows[len(rows) // 2:] if r[key_] is not None]
    if len(half) < SLOPE_RESTS or half[-1][0] - half[0][0] < SLOPE_SPAN:
        return None
    rate = theil_sen(half)
    middle = len(half) // 2
    sustained = min(theil_sen(half[:middle + 1]), theil_sen(half[middle:]))
    return rate, rate * (half[-1][0] - half[0][0]) / 3600, sustained

def judge():
    """The growth of each process since its warm-up; (lines, failures)."""
    lines, bad = [], []
    for (name, pid), rows in rests.items():
        rows = rows[WARMUP:]
        if not rows:
            continue
        rss_limit, share, fd_limit, thread_limit, gpu_limit = LIMITS[name]
        cells = [f"{name:7} {pid:>7} {len(rows):>4}"]
        for key_, limit in (("rss_mb", rss_limit), ("fds", fd_limit), ("threads", thread_limit), ("gpu_mb", gpu_limit)):
            last = rows[-1][key_]
            g = floor_growth(shell_rss[pid]) if name == "shell" and key_ == "rss_mb" else growth(rows, key_)
            if g is None:
                cells.append(f"{'-' if last is None else round(last):>6} {'?':>7}")
                continue
            grew, first = g
            cells.append(f"{round(last):>6} {grew:>+7.0f}")
            if limit and grew > limit and (key_ != "rss_mb" or grew > share * first):
                bad.append(f"{name} {key_} grew by {grew:.0f} over {len(rows)} rests (limit {limit})")
        for key_ in ("used_mb", "anon_mb"):
            if (name, key_) not in SLOPES:
                continue
            found = slope(rows, key_)
            if found is None:
                cells.append(f"{key_[:-3]} ?")
                continue
            rate, rise, sustained = found
            cells.append(f"{key_[:-3]} {rows[-1][key_]:.0f} MB {rate:+.1f}/h")
            limit, noise = SLOPES[(name, key_)]
            if rate > limit and rise > noise and sustained > limit / 2:
                bad.append(f"{name} {key_} is climbing at {rate:.0f} MB an hour ({rise:.0f} MB over the last half; limit {limit} MB/h)")
        if rows[-1]["swaps"] or any(r["swaps"] for r in rows):
            cells.append(f"(without the driver's swap buffers: {rows[-1]['swaps']} now, {max(r['swaps'] for r in rows)} at most, {rows[-1]['swap_mb']:.0f} MB)")
        lines.append(" ".join(cells))
    return lines, bad

def still(what):
    """Left alone, it must stop drawing."""
    global idle_checks
    worst = []
    for _ in range(3):
        before = count_frames()
        time.sleep(8)
        after = count_frames()
        worst.append(after - before)
        if after == before:
            idle_checks += 1
            return
    raise Fail(f"the desktop didn't go still {what}: {worst} frames in three spells of 8 s")

def clear():
    """Back to the same empty desktop."""
    if state()["locked"]:
        unlock()
    ctl("test", "let-go", SUPER)
    ctl("test", "let-go", ALT)
    ctl("test", "size", 1920, 1080)
    set_scale(1.0)
    ctl("workspace", 1)
    key(ESC)
    for w in state()["windows"]:
        ctl("close", w["id"])
    for _ in range(20):
        if not state()["windows"]:
            break
        time.sleep(0.5)
    else:
        for w in state()["windows"]:
            note(f"window {w['id']} {w['app']} didn't close; killing clients")
        for p, n in procs().items():
            if n.startswith("forge-") and p not in (comp, shell, daemon):
                os.kill(p, signal.SIGKILL)
        time.sleep(1)
    # The pointer somewhere nothing hovers.
    point(900, 500)

def rest():
    note("rest")
    # What the last ten cycles ended with, to look at.
    ctl("screenshot", f"{OUT}/cycle-{cycle % 10}.png")
    time.sleep(1)
    clear()
    if FAULT == "ticking" and cycle == 1:
        ctl("launch", LAUNCHER)
    # Toasts leave by themselves.
    time.sleep(7)
    check()
    still("with nothing open")
    # The shell answers when the launcher is asked for.
    before = count_frames()
    key(SUPER, 57)
    time.sleep(2)
    if count_frames() - before < 2:
        raise Fail("the shell doesn't answer: nothing drawn for the launcher")
    key(SUPER, 57)
    time.sleep(3)
    if cycle % 3 == 0:
        for app in ("files", "notes"):
            if app in APPS:
                ctl("launch", binaries[app])
                time.sleep(3)
        point(900, 500)
        time.sleep(3)
        still("with Files and Notes open")
        clear()
        time.sleep(3)
    check()
    sample("rest")

def inject():
    global leaker
    if FAULT == "kill-daemon" and cycle == 2:
        note("FAULT: killing the daemon")
        os.kill(daemon, signal.SIGKILL)
        time.sleep(1)
    if FAULT == "stuck" and cycle == 2:
        note("FAULT: stopping the compositor")
        os.kill(comp, signal.SIGSTOP)
    if FAULT == "leak" and leaker is None:
        note("FAULT: starting a process that leaks")
        code = "import sys\nk=[]\nfor _ in sys.stdin:\n k.append(bytearray(b'x')*30_000_000); k.append(open('/dev/null'))\n print(flush=True)"
        leaker = subprocess.Popen([sys.executable, "-I", "-c", code], env=ENV, stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True)
    if leaker:
        leaker.stdin.write(b"\n")
        leaker.stdin.flush()
        leaker.stdout.readline()

reason = None
done = 0
shell_kills = 0
last_sample = 0
try:
    time.sleep(2)
    while time.time() - start < MINUTES * 60 or cycle == 0:
        cycle += 1
        note(f"cycle {cycle}")
        inject()
        # The shell dies in the third cycle and every tenth after.
        kill_at = rng.randrange(ACTIONS) if cycle % 10 == 3 else -1
        for i in range(ACTIONS):
            if i == kill_at:
                note("kill_shell")
                kill_shell()
                shell_kills += 1
            action = rng.choices([a for a, _ in WEIGHTED], [w for _, w in WEIGHTED])[0]
            note(action.__name__)
            if detail := action():
                note(f"  {detail}")
            done += 1
            pause()
            check()
            if time.time() - last_sample > 15:
                sample("busy")
                last_sample = time.time()
            # Stay within the machine's means.
            cores = (cpu_seconds() - cpu0) / (time.time() - start)
            if cores > MAX_CORES:
                time.sleep(min(5, (cores / MAX_CORES - 1) * 20))
        rest()
        lines, bad = judge()
        if bad:
            raise Fail("; ".join(bad))
        print(f"  {(time.time() - start) / 60:5.1f} min  cycle {cycle}  {done} actions  ok", flush=True)
except Fail as e:
    reason = str(e)
except KeyboardInterrupt:
    reason = "interrupted"
except Exception as e:
    import traceback
    traceback.print_exc()
    reason = f"the soak script itself failed: {e!r}"

elapsed = time.time() - start
if leaker:
    leaker.kill()
# A compositor stopped on purpose must be able to be ended.
if FAULT == "stuck":
    os.kill(comp, signal.SIGCONT)
lines, bad = judge()
summary = [
    f"seed {SEED}   {elapsed / 60:.1f} of {MINUTES:g} minutes   {cycle} cycles   {done} actions   shell killed {shell_kills} times",
    f"idle checks passed: {idle_checks}   frames drawn: {count_frames()}   average CPU: {(cpu_seconds() - cpu0) / elapsed:.2f} cores",
    "",
    "at rest, after warm-up (value at the end, growth first third to last third; then slopes over the last half; ? = too few samples)",
    f"{'process':7} {'pid':>7} {'n':>4} {'RSS MB':>6} {'grew':>7} {'fds':>6} {'grew':>7} {'thread':>6} {'grew':>7} {'GPU MB':>6} {'grew':>7}",
    *lines,
    "",
    f"FAILED: {reason}" if reason else "PASSED" + ("" if any(growth(r[WARMUP:], "rss_mb") for r in rests.values()) else " (too short to judge growth)"),
    f"repeat with: {D}/tools/soak.sh --minutes {MINUTES:g} --seed {SEED}",
    f"logs and samples.csv: {OUT}",
]
print("\n" + "\n".join(summary))
open(f"{OUT}/summary.txt", "w").write("\n".join(summary) + "\n")
sys.exit(1 if reason else 0)
EOF
