# 0006 — Performance budget: measured

`tools/bench.sh` checks PSS per process and idle CPU; exits non-zero on a
regression.

| | Budget | Nested on KDE (2026-11-21) |
|---|---|---|
| Whole DE PSS | < 400 MB | **242 MB** |
| forge-comp | < 80 MB | 89–92 MB (20 MB of it Mesa's libLLVM loaded by the nested EGL; re-measure on TTY) |
| forge-daemon | < 40 MB | 30 MB (10 MB idle without subscribers / NVML) |
| forge-shell | < 250 MB | 120–160 MB |
| Idle CPU, all | < 1 % | **0.71 %** over 30 s |
| Frame time p99 @120 Hz | < 4 ms | not measured (Tracy build: `--features profile`) |
| Login → usable | < 2 s | not measured (needs a real session) |
| Launcher open | < 100 ms | feels instant nested; not instrumented |
