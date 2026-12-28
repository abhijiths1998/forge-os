#!/usr/bin/env bash
# What an idle desktop's memory goes on. Reads only /proc, df and nvidia-smi.
#
#   measure-idle.sh                  this machine, as it is now
#   measure-idle.sh --maps PID       one process, by what is mapped
#   measure-idle.sh --rig [options]  a private headless Hearth (tools/shot.sh),
#                                    measured after it settles
#       --runs N       repeat (default 3), each a fresh desktop
#       --settle SECS  idle time before measuring (default 30)
#       --helpers      also start the session's own helpers (Tongs, clipboard
#                      watchers, Firebrand daemon, permission broker, live
#                      wallpaper), as hearth-session.target does
#       --bin DIR      compositor and daemon from DIR (default target/release)
#       --shell-bin F  another hearth-shell
#       --tongs-bin F  another tongs
#       --helper-env NAME=VALUE   for the helpers' environment (repeatable)
#       --maps NAME    also break down the process called NAME
#     Any other option goes to shot.sh (--env, --shell-env, --config, …).
#     Run it through forge-sandbox/safe.
#
# MB everywhere. PSS counts shared memory once across its users; "private" is
# what goes away with the process; swap is what has been pushed to zram.
set -u

here=$(cd "$(dirname "$0")" && pwd)
de=$(dirname "$here")

# Lines "name pss private shared swap" for the pids given.
per_process() {
    local p
    for p in "$@"; do
        [[ -r /proc/$p/smaps_rollup ]] || continue
        awk -v n="$(tr -d ' ' <"/proc/$p/comm" 2>/dev/null)" '
            /^Pss:/ {P = $2} /^Private_(Clean|Dirty|Hugetlb):/ {R += $2}
            /^Shared_(Clean|Dirty|Hugetlb):/ {S += $2} /^SwapPss:/ {W = $2}
            END {if (P + W > 0) print n, P / 1024, R / 1024, S / 1024, W / 1024}' \
            "/proc/$p/smaps_rollup" 2>/dev/null
    done
}

# Sums them by name, largest first, with a total.
table() {
    awk '{n[$1]++; P[$1] += $2; R[$1] += $3; S[$1] += $4; W[$1] += $5}
        END {for (k in n) print k, n[k], P[k], R[k], S[k], W[k]}' |
        sort -k3,3 -rn | awk -v min="${1:-2}" '
        BEGIN {printf "%-18s %3s %8s %8s %8s %8s\n", "program", "n", "PSS", "private", "shared", "swap"}
        {p += $3; r += $4; w += $6; n += $2}
        $3 + $6 >= min {printf "%-18s %3d %8.1f %8.1f %8.1f %8.1f\n", $1, $2, $3, $4, $5, $6; next}
        {op += $3; on += $2}
        END {if (on) printf "%-18s %3d %8.1f\n", "(smaller ones)", on, op
             printf "%-18s %3d %8.1f %8.1f %8s %8.1f\n", "TOTAL", n, p, r, "", w}'
}

maps() {
    awk '/^[0-9a-f]+-[0-9a-f]+ / {
            name = $6; for (i = 7; i <= NF; i++) name = name " " $i
            if (name == "") name = "[anonymous]"
            else if (name ~ /^\[anon:/) name = name
            else if (name ~ /nvidia[0-9a-z]*$/) name = "[/dev/nvidia*]"
            else sub(/.*\//, "", name)
        }
        /^Pss:/ {P[name] += $2} /^Private_Dirty:/ {D[name] += $2} /^SwapPss:/ {W[name] += $2}
        END {for (k in P) if (P[k] + W[k] >= 1024) printf "%8.1f %8.1f %8.1f  %s\n", P[k] / 1024, D[k] / 1024, W[k] / 1024, k}' \
        "/proc/$1/smaps" | sort -rn | {
        echo "     PSS    dirty     swap  mapping"
        head -25
    }
}

system_wide() {
    echo "--- kernel and system"
    awk '{gsub(":", "", $1); v[$1] = $2 / 1024}
        END {
            printf "total %.0f, free %.0f, available %.0f, used (total - available) %.0f\n", v["MemTotal"], v["MemFree"], v["MemAvailable"], v["MemTotal"] - v["MemAvailable"]
            printf "anonymous %.0f, file cache %.0f, shmem/tmpfs %.0f, swapped %.0f\n", v["AnonPages"], v["Cached"], v["Shmem"], v["SwapTotal"] - v["SwapFree"]
            printf "slab %.0f (unreclaimable %.0f), page tables %.0f, kernel stacks %.0f, vmalloc %.0f, percpu %.0f\n", v["Slab"], v["SUnreclaim"], v["PageTables"] + v["SecPageTables"], v["KernelStack"], v["VmallocUsed"], v["Percpu"]
            # What no counter owns: drivers allocating pages directly (NVIDIA).
            rest = v["MemTotal"] - v["MemFree"] - v["Buffers"] - v["Cached"] - v["SwapCached"] - v["AnonPages"] - v["Slab"] - v["PageTables"] - v["SecPageTables"] - v["KernelStack"] - v["Percpu"] - v["Zswap"]
            printf "not counted anywhere else (driver pages, zram store, firmware) %.0f\n", rest
        }' /proc/meminfo
    awk '{printf "zram: %.0f stored in %.0f of RAM\n", $1 / 1048576, $3 / 1048576}' /sys/block/zram0/mm_stat 2>/dev/null
    echo "zswap enabled: $(cat /sys/module/zswap/parameters/enabled 2>/dev/null)"
    df -m -t tmpfs --output=used,target 2>/dev/null | awk 'NR > 1 && $1 >= 1'
    command -v nvidia-smi >/dev/null && nvidia-smi 2>/dev/null | sed -n '/Processes:/,$p;/MiB \//p'
}

# Every process that appeared since the run began, but weston (which stands in
# for the screen). The sandbox has its own process list, so these are the rig's;
# Xwayland and the like don't carry the run's environment.
rig_pids() {
    local p
    for p in /proc/[0-9]*; do
        p=${p#/proc/}
        [[ " $1 " == *" $p "* || $p == $$ || $p == "$BASHPID" ]] && continue
        [[ $(cat "/proc/$p/comm" 2>/dev/null) == weston* ]] && continue
        echo "$p"
    done
}

rig() {
    local runs=3 settle=30 helpers=0 bin="" shell_bin="" tongs="$de/../apps/tongs/build/linux/x64/release/bundle/tongs" breakdown=() pass=() helper_env=()
    while (($#)); do
        case $1 in
        --runs) runs=$2; shift ;;
        --settle) settle=$2; shift ;;
        --helpers) helpers=1 ;;
        --bin) bin=$2; shift ;;
        --shell-bin) shell_bin=$2; shift ;;
        --tongs-bin) tongs=$(realpath "$2"); shift ;;
        --maps) breakdown+=("$2"); shift ;;
        --helper-env) helper_env+=("$2"); shift ;;
        *) pass+=("$1") ;;
        esac
        shift
    done
    # A short path (sockets have a 107-byte limit). In the sandbox this is a
    # private tmpfs holding a few small files.
    [[ ${FORGE_SANDBOX:-} == 1 ]] || { echo "--rig: run it through forge-sandbox/safe" >&2; return 1; }
    export TMPDIR=${XDG_MEM_TMP:-/run/user/$(id -u)}
    mkdir -p "$TMPDIR"
    local shot=$de/tools/shot.sh
    # Another build of the desktop: a copy of the rig that looks there.
    if [[ -n $bin$shell_bin ]]; then
        shot=$TMPDIR/shot-mem.sh
        sed -e "s|^D=.*|D=$de|" \
            ${bin:+-e "s|^B=.*|B=$(realpath "$bin")|"} \
            ${shell_bin:+-e "s|^SHELL_BIN=.*|SHELL_BIN=$(realpath "$shell_bin")|"} \
            "$de/tools/shot.sh" >"$shot"
        chmod +x "$shot"
    fi
    local run out w env_line totals=()
    for ((run = 1; run <= runs; run++)); do
        local before
        before=$(cd /proc && echo [0-9]*)
        out=$("$shot" --new-user --keep --wait 5 --out "$TMPDIR/idle.png" ${pass[@]+"${pass[@]}"}) || {
            echo "$out"
            return 1
        }
        env_line=$(sed -n 's/^  export //p' <<<"$out")
        w=$(sed -n 's/^left running (logs in \(.*\)):$/\1/p' <<<"$out")
        if ((helpers)); then
            (
                eval "export $env_line"
                export GDK_BACKEND=wayland
                # The live wallpaper as a user who picked one has it.
                printf '[live]\nsource = "aurora"\nfps = 30\nscale = 0.5\n' >"$XDG_CONFIG_HOME/forge/wallpapers.toml"
                start() { setsid env ${helper_env[@]+"${helper_env[@]}"} "$@" </dev/null >>"$w/helpers.log" 2>&1 & }
                start "$tongs" --background
                start "$de/../apps/firebrand-daemon/build/firebrand-daemon"
                start "$de/target/release/touchstone" broker
                start wl-paste --type text --watch cliphist store
                start wl-paste --type image --watch cliphist store
                start wl-clip-persist --clipboard regular
                start "$de/target/release/forge-livewall"
            )
        fi
        sleep "$settle"
        local pids
        mapfile -t pids < <(rig_pids "$before")
        echo "=== run $run of $runs, idle ${settle}s"
        per_process "${pids[@]}" | tee "$TMPDIR/rows" | table 1
        totals+=("$(awk '{p += $2; r += $3} END {printf "%.0f/%.0f", p, r}' "$TMPDIR/rows")")
        local name p
        for name in ${breakdown[@]+"${breakdown[@]}"}; do
            for p in "${pids[@]}"; do
                [[ $(cat "/proc/$p/comm" 2>/dev/null) == "$name" ]] || continue
                echo "--- $name"
                maps "$p"
                break
            done
        done
        if ((run == runs)); then
            system_wide
            if [[ -s $w/helpers.log ]]; then echo "--- what the helpers said"; tail -8 "$w/helpers.log"; fi
        fi
        "$shot" --stop "$w"
    done
    echo "=== PSS/private per run: ${totals[*]}"
}

case ${1:-} in
--rig) shift; rig "$@" ;;
--maps) maps "$2" ;;
-h | --help) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//' ;;
*)
    mapfile -t all < <(cd /proc && printf '%s\n' [0-9]*)
    echo "--- processes you can read (root's show only with sudo)"
    per_process "${all[@]}" | table 8
    system_wide
    ;;
esac
