#!/usr/bin/env bash
# ForgeDE performance budget (docs/adr/0006-budget.md). Run against a
# running ForgeDE (real session or `just nested`); exits non-zero if any
# number is over budget.
#
#   tools/bench.sh [seconds]     idle-CPU window, default 60 (plan: 300)
#
# Memory is PSS (shared libraries split fairly, as smem reports it). Frame
# times need the Tracy build: cargo build --release -p hearth-comp --features profile.
set -u
secs=${1:-60}
fail=0
declare -A budget_mb=([hearth-comp]=80 [hearth-daemon]=40 [hearth-shell]=250)
total_budget_mb=400
cpu_budget_pct=1.0

pss_mb() { awk '/^Pss:/{print int($2/1024)}' "/proc/$1/smaps_rollup" 2>/dev/null; }
ticks() { awk '{print $14+$15}' "/proc/$1/stat" 2>/dev/null; }

declare -A pid
total=0
printf '%-14s %8s %8s\n' process 'PSS MB' budget
for p in hearth-comp hearth-daemon hearth-shell; do
    pid[$p]=$(pgrep -x "$p" | head -1)
    if [[ -z ${pid[$p]} ]]; then
        echo "$p: not running"; fail=1; continue
    fi
    m=$(pss_mb "${pid[$p]}")
    total=$((total + m))
    flag=""; (( m > ${budget_mb[$p]} )) && { flag="  OVER"; fail=1; }
    printf '%-14s %8d %8d%s\n' "$p" "$m" "${budget_mb[$p]}" "$flag"
done
flag=""; (( total > total_budget_mb )) && { flag="  OVER"; fail=1; }
printf '%-14s %8d %8d%s\n' total "$total" "$total_budget_mb" "$flag"

echo "idle CPU over ${secs}s (don't touch the mouse)…"
hz=$(getconf CLK_TCK)
declare -A t0
for p in "${!pid[@]}"; do [[ -n ${pid[$p]} ]] && t0[$p]=$(ticks "${pid[$p]}"); done
sleep "$secs"
sum=0
for p in "${!t0[@]}"; do
    t1=$(ticks "${pid[$p]}")
    pct=$(awk -v a="${t0[$p]}" -v b="$t1" -v hz="$hz" -v s="$secs" 'BEGIN{printf "%.2f", (b-a)/hz/s*100}')
    sum=$(awk -v a="$sum" -v b="$pct" 'BEGIN{printf "%.2f", a+b}')
    printf '%-14s %6s%%\n' "$p" "$pct"
done
over=$(awk -v s="$sum" -v b="$cpu_budget_pct" 'BEGIN{print (s>b)?1:0}')
flag=""; [[ $over == 1 ]] && { flag="  OVER"; fail=1; }
printf '%-14s %6s%%  (budget %s%%)%s\n' total "$sum" "$cpu_budget_pct" "$flag"
exit $fail
