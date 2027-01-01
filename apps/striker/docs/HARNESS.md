# The harness around the assistant's model

The assistant's model is small. The loop around it (`core/src/assistant.rs`,
`core/src/harness.rs`, parts translated from Odysseus in `core/src/odysseus/`)
catches the mistakes small models make. It runs nothing and allows nothing by
itself: every call goes through the same checks and clicks as before.

## What each part does

| Part (name when it fires) | What happens |
|---|---|
| Mended calls (`repair`) | A number or true/false given as text, one object where a list is meant, arguments encoded twice, an unknown extra field, a tool name in another case or with `-`/`_`: mended from the tool's schema, then checked as usual. `desktop` steps are never edited. |
| Refusals that teach (`teach`) | The one field and what it may be. Nothing of the model's call is repeated back. |
| Promise, empty, bare heading (`promise`, `empty`) | Asked once more; the promise leaves the screen. |
| Claim without a result (`claim`, `claim-note`) | "Done" with no carried-out desktop action: asked once; if it still says so, a line under the answer says nothing was changed. When the user asks how something went ("did you…?"), changes from earlier messages count. |
| Repeats (`repeat`, `other-way`) | The same read is not run twice in a request. Two searches with no match: told once to try names instead of contents, or the reverse. Desktop changes are never skipped. |
| Always an answer (`last-step`, `recovery`) | The last step is told to answer from what it has; a call there is not run and gets one more step. |
| Circles (`runaway`) | Text or reasoning repeating one stretch is cut, and tried once more without thinking. A second time, the text from before the repeating is kept, with a note. |
| The week | The system prompt gives weekday, date, time zone and the next seven days. |
| Long results (`cut`) | Over 8,000 bytes: the start and the lines sharing words with the question, and what was left out. |

The system prompt and tool list stay byte for byte the same while a request is
answered, and everything new comes at the end, so the engine can reuse what it
has read.

What the harness says to the model is marked as its own, is sent for that
request only, and is never saved in the conversation. There is no narrower tool
menu: nothing measured called for one with six tools.

## Benchmark

36 whole conversations on a made-up desktop and home, 13 of them held back
(never tuned against), scored by calls, desktop state and key facts. Six use
web search, against a made-up search server and saved pages
(`core/examples/pages/`), two of them pages that give orders. Standing in for
the internet works only in a debug build: a `--release` build leaves those six
out and says so.

    cd apps/striker/core
    cargo build --example agent                        # with the web tasks
    ./target/debug/examples/agent --fake               # the tasks themselves
    ./target/debug/examples/agent --url 127.0.0.1:PORT --key KEY --model NAME \
        --runs 2 --log results.jsonl                   # an OpenAI-style server

`--against other.jsonl` lists what went from fail to pass and back, with a sign
test. Failed tasks are saved with the kind of failure.
`--only a,b`, `--set tuned|held|all`, `--think`, `--show`, `--limit SECONDS`.
`--log` saves each finished task and skips it next time. Before each task it
waits until the graphics card is under 20 % busy and the processor under 80 °C.
Any server that speaks OpenAI's `/v1/chat/completions` with tools will do
(`--model` names the model). It is asked as llama.cpp's server is: thinking off goes to the
chat template (`chat_template_kwargs.enable_thinking`).

## Results

**The proof is open.** The run was cut short: the model it used was removed
from the computer while it ran. It is to be done again on the model that
replaces it.

Only three before/after pairs finished (one run each, CPU only, 2 cores,
thinking off), so nothing here is a measurement of how good the harness is:

| Task | Old loop | With the harness |
|---|---|---|
| meeting (two settings) | pass, 129 s | pass, 120 s |
| h-content (held back) | fail, 156 s | pass, 146 s |
| content-wifi | fail, 161 s | pass, 158 s |

Two tasks went from fail to pass and none the other way; with three pairs that
is within chance (sign test p = 0.50). What the transcripts show: the old loop
searched file names again and again and never looked inside; with the harness,
the hint after two misses (`other-way`) made the model search inside, in both
tasks. No other part fired in these pairs, so nothing is known about the rest
on a real model. No part was dropped. Timings are not to be compared: other
work was running on the computer.

The finished tasks, with the kind of each failure, are in
`harness-results.jsonl`.
