# Ajax' speed in Striker (measured 2027-01-02)

Laptop: Ryzen 5 7235HS, 24 GB, RTX 3050 with 6 GB. llama.cpp 1.2.0, Vulkan,
Ajax 9B Q4_K_M with its adapter, 16k context, 4 threads, temperature 0. Written
tokens per second; only runs in which other programs used less than 1.2 cores.

| Setup | kept free on the card | layers on it | prose | tool call | after 900 tokens |
|---|---|---|---|---|---|
| before: f16 cache | 1024 MB | 23 of 34 | 13.1 | 13.0 | 12.8 |
| q8_0, drafts 3, less was free | 640 MB | 18 | 11.5 | 17.7 | 12.7 |
| q8_0, drafts 3, sure ones only | 640 MB | 25 | 15.9 | 24.9 | 16.5 |
| q8_0, drafts 2, sure ones only | 640 MB | 25 | 15.4 | 24.7 | 16.5 |
| q8_0, drafts 1 | 640 MB | 25 | 18.1 | 19.9 | 18.0 |
| q8_0, drafts 1 | 1024 MB | 22 | 16.0 | 18.1 | 16.4 |
| q8_0, drafts 1, less was free | 1024 MB | 16 | 12.4 | 13.8 | 13.2 |
| **q8_0, drafts 2, sure ones only** (two runs) | 1024 MB | 22 | 14.5, 14.3 | 22.2, 22.6 | 15.7, 15.6 |

"Sure ones only" is `--spec-draft-p-min 0.7`. The last row is what Striker uses
for Ajax. Each row is one run unless it says two: differences of a few per cent
mean nothing.

- 640 MB is a little faster and not used: `--fit` doesn't count the adapter
  (up to 260 MB on the card), and one start of three at 640 MB without drafting
  ran out of card memory.
- Such a start looked like a damaged adapter, because llama.cpp says both. Lack
  of card memory now counts first, and Striker starts again with less on the card.
- Not measured: whether q8_0 changes the answers, other cards, other models.
  The others keep f16 and don't draft.

In Striker itself (`striker engine speed model`, three runs each, plain text):
2.1.1 wrote 13.3, 13.5 and 13.6 tokens a second, this version 15.1, 15.0 and 14.8.
The first start after the update can be slower once (6.8 was seen), probably
while the card's programs for drafting are compiled.
