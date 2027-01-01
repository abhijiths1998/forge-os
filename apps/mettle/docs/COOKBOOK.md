# Mettle: the Cookbook workflow

The user likes how Odysseus' Cookbook works and wants it in Mettle. Source:
github.com/odysseus-dev/odysseus at 2594a67 (AGPL-3.0-or-later). Design: the
"Mettle" board of https://claude.ai/artifact/J3AZt4wnF917d3yRrFxSG6.

## What is ported

1. Look at the computer (card, its memory, RAM), with "Check again", and try
   the list without the card.
2. Every model with fit, size and estimated speed for this computer.
3. Download by list, search or pasted Hugging Face link; goes on when the
   window is closed; pause and resume.
4. Launch with Quality, Balanced or Speed, worked out for this computer; all
   settings folded away. Starting, Running, Stopped, Did not start.
5. A failed start is explained in plain words, with buttons that fix it and
   start again. The log is one click away.
6. Ajax has tested settings, so nobody has to know them.

Not ported: Windows, macOS, SSH servers, Docker, vLLM, SGLang, MLX, Ollama,
image models, several cards, schedules, accounts and Hugging Face tokens.

## From where

| Theirs | Ours |
|---|---|
| services/hwfit/fit.py, models.py, kv_cache.py | fit, memory and speed estimates |
| services/hwfit/profiles.py | Quality, Balanced, Speed |
| services/hwfit/hf_discovery.py | search on Hugging Face |
| static/js/cookbook-diagnosis.js (llama.cpp parts only) | explained failures |
| static/js/cookbookAjax.js | Ajax' settings |

Rust, in a crate of its own (`de/crates/forge-models`), since it is a
translation: each file with an AGPL-3.0-or-later SPDX line, its origin and
commit, and credit in the licence files. hwfit itself adapts llmfit (MIT): keep
that notice too. No Python. Mettle stays Flutter and asks a small command for
JSON, as it asks forge-assistant now.

## Units, one at a time

1. **Fit.** The crate, a command that prints JSON, unit tests. Compare with
   their Python on the same inputs: same fit word, numbers within 5 %.
2. **Engine.** Start and stop llama.cpp through forge-engine: bound to
   127.0.0.1 with a random key, stopped when unused, `--lora` for Ajax.
   forge-assistant reads models.json; old Medium and Large installs keep
   working and are never deleted by an update.
3. **Window.** Launch, Download, Engine, Settings, from the design.
4. **Failures.** Real llama.cpp logs as test data: card out of memory, killed
   for lack of RAM, missing adapter, damaged file, port in use, engine too old.
5. **Search and links.** Only asks Hugging Face when the user opens or searches.
   GGUF files only, checked by the checksum the site gives, marked as not
   checked by Forge. A pasted link may only be a huggingface.co repository.

## Rules

- Heat: this laptop froze twice under load. "Cool running" is on by default.
- Estimates are called estimates; after a first start show the measured speed.
- Ajax' card says that its refusals were removed.
- One engine: llama.cpp. The user dropped Bonsai, Qwen4 35B and colibri
  (2027-01-01). Mettle offers no colibri model any more; models someone already
  has keep working until they remove them.
- Card and RAM together, always (user, 2027-01-01: "we need to use both vram
  and ram"). Fill the card first, put the rest in RAM:
  - Packages: llama-cpp plus ggml-vulkan (3.4 MB; NVIDIA, AMD and Intel).
    llama-cpp alone uses only the processor. ggml-cuda needs all of CUDA: only
    if Vulkan measures clearly slower here.
  - Leave `-ngl` unset and `--fit on` with `--fit-target 1024`, so 1 GB of the
    card stays free for the desktop. MoE models (MiniCPM5): experts in RAM, the
    rest on the card (`--n-cpu-moe`, or `--moe-cache-fit`); measure both.
    Dense ones (Ajax): whole layers, compared with `--n-cpu-ffn`.
  - Check free card memory and RAM right before the start, not total. If a
    start fails for lack of card memory, retry once with less on the card, then
    with the processor only, and say so.
  - Launch shows how much is on the card and how much is in RAM, as llama.cpp
    reports it, never a guess.
  - Check options with `llama-server --help` of the installed version: the list
    above is from the project's current README, not from 1.2.0.
- Streaming (user asked 2027-01-01). Answers appear word by word already.
  Weights:
  - MoE models: try `--moe-cache-mib` (in 1.2.0): experts stay in RAM and the
    busy ones are kept on the card. Measure MiniCPM5 with and without it.
  - From the drive: llama.cpp maps the file, so a model larger than RAM can
    start, but this laptop's drive reads 1.6 GB/s. A dense model that is 5 GB
    too big gets about 0.3 tokens/s. Never the default: call it too big, with
    "Start anyway" and the reason.
