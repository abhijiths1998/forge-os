# forge-tier

Which of the four tiers this computer is (docs/FORGE-2.1.md, "Four tiers of
computer"). It reads /proc and /sys, times the processor for an eighth of a
second and draws a picture nobody sees. It takes under five seconds, needs no
network and sends nothing.

    forge-tier detect --json

The choice is in `/etc/forge/tier.json`: `tier`, `chosen_by` ("setup" or
"update"), `look` (only after setup) and `monster`. hearth-comp reads it for
the glass when forge.toml's `effects.look` is empty.

The thresholds are `limits` in src/lib.rs; the made-up computers they are
tested against are in src/tests.rs. What tiers 1 and 2 leave out is
`/usr/share/forge/tiers.json` (packages/forge-groups).

    cargo test
