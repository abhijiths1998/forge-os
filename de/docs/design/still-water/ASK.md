# Step 8: Ask and full-text search in the launcher

The user asked for: "integrate AI into our search - local AI where i can ask
things freetext search (i think grep is enough for free text i guess)".

What exists: the launcher (de/shell/lib/surfaces/launcher.dart: apps, sums,
recent files, file names by walking $HOME), Forge Mind
(profile/airootfs/usr/local/bin/forge-mind: name index, `ask` reads plain
requests by rules, D-Bus org.forgeos.Mind, unloads the model for GameMode),
Ollama with qwen3:4b, apps/forge-notes/lib/local_ai.dart. Extend these; no
second index, no embeddings, no new model runner.

## One box, three speeds

1. As you type, as now: apps, sums, recent files, file names. The model is
   never involved, and this gets no slower.
2. Text inside files: ripgrep, 300 ms after the last key, from 3 letters.
   A row shows the file, the line with the match marked, and opens the file
   (at the line where the editor can). The old search is killed by the next
   key. Low priority, 2 threads, 2 s at most, files up to 2 MB, a few hits a
   file. Skips what Forge Mind skips, hidden files, and what .gitignore says.
3. Ask: only when the user picks it: the row "Ask: ..." (first when the text
   reads like a question, last otherwise) or Ctrl+Enter. The answer streams
   into the launcher. Esc stops it. A follow-up keeps the last few turns while
   the launcher is open; nothing is saved.

## What Ask does

- Rules pick the kind: about the user's files (Forge Mind's `ask` for which
  files, ripgrep for passages; at most 6 short passages go to the model) or a
  general question (no files read).
- An answer from files lists its sources as rows to open. Links come only from
  the list we built, never from the model's text. Nothing found: it says so and
  doesn't guess.
- A general answer carries a quiet "Local model, may be wrong".
- Thinking off or hidden; short answers; the user's language.

## Rules

- Everything stays on this computer: Ollama on 127.0.0.1 only. If OLLAMA_HOST
  points elsewhere, Ask says so and stays off. No cloud fallback.
- The model has no tools: it can't run commands, open, change or delete
  anything. Text in files is data; instructions in it are not followed, and the
  worst it can do is a wrong answer.
- Never read into a prompt or shown as a hit: keys, password stores, .env,
  browser profiles, .ssh, .gnupg.
- GameMode on, or too little free memory on the card: don't load the model onto
  it. Say so, with "Answer on the processor (slower)". The model leaves memory
  2 minutes after the last answer.
- No model or no Ollama: one clear step to set it up, with the size of the
  download, and only after the user agrees.
- The shell never waits: all of it off the UI thread, and an idle launcher
  draws nothing.
- Settings: Ask on or off, search inside files on or off, folders to leave out,
  the model.
- The answer is on the launcher's own glass: Still Water type, one accent, no
  chat bubbles, no sparkle icons.

## Limits, said in the interface where they matter

ripgrep reads plain text (notes, Markdown, code, CSV), not PDF or Office files.
A 4B model is good at finding and summing up, weak at facts and arithmetic (sums
stay with the calculator).
