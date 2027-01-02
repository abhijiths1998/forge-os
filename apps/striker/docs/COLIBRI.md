# The assistant's models

## llama.cpp

`assistant=model` runs one model with llama.cpp's `llama-server`, in the box
described below. Mettle writes these; every value is checked again.

| key | value |
|---|---|
| `model_id`, `model_name` | as in `models.json`. `minicpm5-15b` is the default; `ajax-9b` must have its adapter |
| `model_file` | absolute path of the `.gguf` (the first part, if split) |
| `model_adapter` | LoRA `.gguf`, or empty |
| `model_context` | 1024 to 262144, default 16384 |
| `model_cache` | `f16` (default), `q8_0`, `q4_0`; for `ajax-9b` `f16` means its own default, `q8_0` |
| `model_idle_minutes` | default 10 |
| `model_place` | `shared` (default: card first, the rest in memory) or `processor` |
| `model_draft` | `mtp` turns on MTP drafting, `off` turns it off; on by default for `ajax-9b` only (`docs/AJAX-SPEED.md`) |

`striker engine start model` and `speed model` work as for the others.
`status` adds `model_id`, `model_name`, `place` (`card`, `shared`, `processor`),
`card_bytes`, `ram_bytes`, `context`, `fell_back`, `tokens_per_second`, and
after a failed start `kind` and `why`. The log of the last start is
`~/.local/share/striker/engine.log`.

## colibri

## Settings Striker reads

`~/.config/forge/mind.conf` (over `/etc/forge/mind.conf`), one `key=value` a
line. `forge-assistant` must write these; Striker's settings page writes the
same ones and keeps every other line.

| key | value |
|---|---|
| `assistant` | `none`, `model` (llama.cpp's, the `model_*` lines above), or `medium` or `large` (colibri, offered no more). Unset: an existing Ollama setup (`model=`, `ollama=`) works as before. |
| `medium_model` | Ternary-Bonsai-2-9B: the `.gguf`, a folder holding it, or a colibri model folder |
| `large_model` | Qwen4-35B-A3B: the same three forms |
| `medium_idle_minutes` | default 10 |
| `large_idle_minutes` | default 10 |

`model=` stays what it was, the Ollama model's name, so it is not used for the
choice. `colibri_model` and `colibri_url` are not read: Striker starts colibri
itself, boxed, and no server has to run.

colibri is found at `~/.local/share/colibri` (or `/usr/lib/colibri`), its
engine package under `~/.local/share/forge-assistant/colibri/components` or
beside it.

## Commands for Mettle

Setting models up is Mettle's (`mettle`). Mettle never starts colibri itself:
it asks Striker. All output is JSON, one object a line; `<model>` is `model`,
`medium` or `large`. Exit code 0 is success; else the last line has `"error"`.

    striker engine status
    striker engine start <model>
    striker engine stop
    striker engine speed <model>

One engine host process serves them, the panel and the assistant, so only one
model is ever in memory. It appears when first needed and goes when the model
stops. Nothing starts at login.

`status` (never starts anything):

    {"state":"off"|"loading"|"ready","model":"medium"|"large"|null,
     "said":"the engine's last line","loading_seconds":12,"idle_left_seconds":540,
     "engine_memory_bytes":3100000000,"memory_free_bytes":9000000000,
     "graphics_free_bytes":5200000000|null,"installed":["medium","large"]}

`start` prints `{"state":"loading","model":…,"loading_seconds":…,"said":…}`
about once a second, then `{"state":"ready","model":…,"loading_seconds":…}`
and exits; the model stays until idle, a game, or `stop`. Interrupting it
before "ready" stops the loading. Starting one model stops the other, unless it
is answering.

`stop` prints `{"state":"off"}`.

`speed` loads the model if needed (same progress lines), has it write a short
fixed answer, and ends with:

    {"state":"done","model":"medium","load_seconds":14.2,
     "first_token_seconds":1.3,"tokens":128,"tokens_per_second":9.8}

`load_seconds` is 0 when it was loaded already.

## Proposal: colibri and a model on a fresh Forge

Nothing of this ships in the ISO: it is fetched when the user asks in Mettle,
by `forge-assistant` (packages/forge-groups), into the home folder. Striker's
package does not require colibri.

What is fetched, from the pinned release
(`github.com/JustVugg/colibri/releases/download/v2.5.0`), sizes as listed there
and in `forge-groups/assistant.json`:

| what | size | checked by |
|---|---|---|
| terminal bundle (its own Python) | 99 MB, 327 MB unpacked | SHA-256 in `assistant.json`, then colibri's installer |
| engine package `linux-x86_64-cuda13-qwen36` (serves both models; NVIDIA driver 580.65+, also runs on the CPU) | 127 MB | ed25519-signed `colibri-components.json`, SHA-256 |
| or `linux-x86_64-rocm-qwen36` / `-vulkan` | 58 MB / 20 MB | the same |
| Medium: Ternary-Bonsai-2-9B Q2_0 (Apache-2.0; Prism ML asks for "Created using Bonsai by Prism ML" where it is deployed) | 2.56 GB | SHA-256 |
| Large: Qwen4-35B-A3B UD-IQ4_XS, two parts, and its MTP head | 32.0 GB + 1.6 GB | SHA-256 |

What the `ai` group would need:

- `bubblewrap` (already on the ISO). Without it Striker refuses to start
  colibri; it never runs it unboxed.
- no `colibri` package and no service: `forge-assistant` installs into
  `~/.local/share/colibri`, and Striker starts it only for a conversation.
- `ollama`/`ollama-vulkan` only for people who already use them; Striker no
  longer offers them as a choice.
- Mettle's own needs (`jq`, `curl`) as `forge-groups` has them.

## The box

Each start of colibri (and each `colibri import`) runs under `bwrap` with every
namespace unshared, all capabilities dropped and an empty environment.

Inside: `/usr` and a few files of `/etc`, the hardware parts of
`/sys` read-only, the graphics
devices, colibri and its engine packages read-only, the model's files read-only
one by one, a state folder of its own (`~/.local/share/striker/engine`) as
HOME, and one folder for a Unix socket. No home folder, no session bus, no
network but its own loopback: the Striker program, inside, passes the socket to
colibri's port. The key goes by environment, never on a command line.
`HF_HUB_OFFLINE=1`.

What the box does not stop:

- the graphics driver is reachable (`/dev/nvidia*`, `/dev/dri`): a flaw in it
  or in the kernel is outside what bubblewrap can contain;
- there is no seccomp filter;
- what the engine answers goes to Striker. It is shown as text, and its tool
  calls are checked like any model's (`core/src/tools.rs`), but a hostile model
  can mislead in words;
- it can write what it likes into its own state folder.
