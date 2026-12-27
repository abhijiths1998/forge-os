# Forge Notes

Notes that can listen. Forge Notes is a Markdown notes app first. Any note can
record what the computer is playing, such as a class, a meeting or a video, or
it can record the whole screen. It transcribes the recording on this computer
and adds AI notes to the note: summary, deadlines, detailed notes, key terms,
and questions and answers.

- **Notes:** plain Markdown in `~/Documents/Forge Notes/<note>/note.md`.
  - Saved as you type.
  - Write and Read views.
  - Toolbar for headings, lists, checklists, quotes and code.
  - Ctrl+Shift+T inserts the time, for notes during class.
  - Lists continue when you press Enter.
- **Recording**
  - Audio records the computer's sound, optionally with the microphone.
  - Screen records the screen and its sound with gpu-screen-recorder. On Hyprland it records the focused monitor; elsewhere the screen-share portal asks which screen or window.
  - Pause and resume. Paused time isn't recorded.
  - Recording keeps going with the window closed.
- **Transcription:** whisper.cpp with large-v3-turbo and Silero VAD.
  - Runs on the GPU when ggml has a GPU backend.
  - If the GPU is full, it unloads an idle Ollama model and tries again, then falls back to the CPU.
- **Mixed languages (Windows):** pick every language spoken under
  "Languages spoken", for example Malayalam, Tamil and English.
  - `fn-transcribe` (`windows/transcribe`, built on the whisper.cpp library
    next to whisper-cli) splits the audio into stretches of speech. It
    detects each stretch's language, choosing only among the picked ones,
    and transcribes it in that language. Models load once.
  - Malayalam and Tamil use AI4Bharat's IndicWhisper (MIT), Whisper medium
    fine-tuned per language and much better than stock Whisper on them
    (~540 MB each, downloaded when the language is picked). The models are
    published by `.github/workflows/forge-notes-models.yml` on the release
    `forge-notes-models`. Without them, the general model is used.
  - The transcript (`transcript.jsonl`) has each line's language, shown in
    the transcript view. With Teams captions from the same call, each line
    also gets the speaker's name: the words come from whisper, the names
    from Teams.
  - AI notes are written in the "Write notes in" language (`notes_lang`,
    English by default).
  - One language with no special model still uses whisper-cli. On Linux,
    several languages mean whisper guesses one for the whole recording.
- **AI notes:** written by Claude (the Claude Code CLI, if installed) or by
  Ollama (Forge Mind's model by default), and appended to the note once.
  Choose under Settings: Auto, Claude, Local or Off.
- **A local model that fits (Windows installer):** the setup wizard has an
  "AI notes" page, ticked when Claude Code isn't installed. It offers the
  biggest qwen3 that fits the graphics card's memory (16 GB: 14b, 8 GB: 8b,
  4 GB: 4b), or the RAM when there is no such card (16 GB: 4b, 8 GB: 1.7b)
  (`lib/local_ai.dart`). At the end of the install it installs Ollama if
  needed (per-user), starts it, downloads the model and sets
  `ollama_model=`, with progress in the wizard. Behind it:
  `forge-notes-rec local-ai` (what fits) and
  `local-ai install [model] [--status file]`. On Linux, Forge OS ships
  Ollama and Forge Mind's model; Settings shows what fits.
- **Transcripts:** searchable, with timestamps. Click a time to play the
  recording from there (mpv or VLC).
- **Captions recordings (Windows): who said what, from any meeting app.**
  - The **Captions** button films only the box around the live captions
    (Teams, Zoom, Meet, Windows Live Captions...), 2 frames a second, with
    the sound. The first time you drag the box (`tools\fn-region.ps1`); it is
    kept (`caption_region=x,y,w,h`), and "Change captions area" redraws it.
  - Afterwards, frames where the captions changed are read with Windows' own
    text recognition (`tools\fn-ocr.ps1`). `lib/caption_ocr.dart` then works
    out the speaker: a name is a short line in smaller letters than the text
    under it, or "Name: text". It follows each caption as it grows, gets
    corrected and scrolls, keeps its fullest form, and drops avatars and
    specks from frames caught mid-scroll. The result is `captions-ocr.jsonl`.
  - From there it is like Teams captions. English only: the transcript is
    the captions. Other languages: the words come from whisper/IndicWhisper
    and the names from the captions.
  - Windows reads Latin script (the profile's OCR languages, at least
    English), so names and English captions; not Tamil or Malayalam script.
  - When a Teams call starts and a captions area is set, "Record" makes a
    captions recording.
- **Microsoft Teams calls (Windows): who said what.**
  - When a Teams call starts, the app offers to record it into a new note
    ("Teams call · <date>", with the microphone). When the call ends, it offers
    to stop. It knows Teams is in a call from the per-app microphone record that
    Windows keeps for its privacy indicator (`teamsInCall` in `lib/captions.dart`).
  - While anything records and Teams is running, `fn-captions.exe` reads
    Teams' live captions panel through UI Automation into
    `<recording>/captions.jsonl`. Live captions must be on in the meeting
    (More > Language and speech > Show live captions).
  - If captions were read, the transcript comes from them, as
    `Speaker: text` lines, instead of from whisper. The transcript view
    shows each speaker's name in its own colour, and the AI notes say who
    owns each action item. "Transcribe from the sound instead" in the
    recording's menu runs whisper (`process <dir> --whisper`).
  - Settings > Microsoft Teams turns either part off (`teams_captions=0`,
    `teams_detect=0`).
  - If a Teams update breaks it, run `forge-notes-rec captions-dump` during a
    call with captions on. It writes how Teams' window looks to UI Automation
    to `Documents\Forge Notes\teams-captions-dump.txt`, marking possible
    captions panels.

## Pieces

| Path | What |
|---|---|
| `lib/` | Flutter UI on `forge_ui`: `main.dart` (shell, sidebar, settings), `editor.dart`, `recorder.dart`, `store.dart` (files + engine calls) |
| `bin/forge-notes-rec` | The engine. The app only reads the files it leaves |
| `linux/runner/` | GTK runner: unique app `org.forgeos.notes`, glass title bar, saves the note before closing |
| `data/` | `.desktop` file (with a "Record into a new note" action) and icon |

### forge-notes-rec

```
forge-notes-rec start <note-dir> [--screen] [--mic] [--lang xx]
forge-notes-rec quick [--screen]       new note "Recording · <date>" + start
forge-notes-rec pause | resume | toggle-pause | stop
forge-notes-rec toggle                 stop if recording, else quick
forge-notes-rec status | doctor | setup
forge-notes-rec process | summarize <recording-dir>
forge-notes-rec import <note-dir> <file>
```

- **Runtime state:** `$XDG_RUNTIME_DIR/forge-notes/`.
- **Per-recording stage:** `<recording>/.status`, which moves through `recording`, `paused`, `converting`, `preparing`, `transcribing`, `summarizing`, and then `done` or `failed`.
- **How pause works:**
  - Audio recordings stop ffmpeg and start a new segment on resume. The segments are joined on stop.
  - Screen recordings use gpu-screen-recorder's own pause (SIGUSR2).
- **Settings:** `~/.config/forge-notes/config`, using `ai=auto|claude|ollama|nvidia|none`, `ollama_model=`, `nvidia_model=`, `nvidia_api_key=`, `style=precise|standard|detailed` (how thorough the AI notes are), `langs=` (e.g. `ml,ta,en`), `notes_lang=`, `mic=`, `teams_captions=` and `teams_detect=`.
- **Models:**
  - The engine looks in `~/.local/share/forge-notes/models`.
  - `forge-notes-rec setup`, or the app's Download button, fetches them.
  - The whisper binary is `$FORGE_NOTES_WHISPER`, or else `whisper-cli` on the PATH.

## Forge OS

| Where | What |
|---|---|
| Super+Alt+N | Open Forge Notes |
| Super+Alt+Shift+N | Pause or resume the recording |
| Launcher actions | "Record a class or meeting" and "Pause or resume the notes recording" |
| Window rules | Hyprland's `org.forgeos.*` rules apply (glass, blur) |
| Theme | Follows `~/.config/forge/theme.json`, re-read every 3 s like the other apps |
| Search | Notes are plain files under `~/Documents`, so Forge Mind indexes them |

## Build

```
flutter build linux --release      # or: makepkg (PKGBUILD), apps/build-packages.sh in the ISO build
```

## Windows

The same app builds for Windows; `.github/workflows/forge-notes.yml` makes an
installer (`ForgeNotesSetup-<version>-x64.exe`, per-user, no admin) and a
portable `.zip`. The Forge OS bits (theme files, keybinds, launcher actions)
don't apply there; everything else does.

| Piece | Windows |
|---|---|
| Engine | `lib/engine.dart` compiled to `forge-notes-rec.exe`: the same commands and files as the bash engine |
| Teams captions | `windows/captions/fn_captions.cpp` (`tools\fn-captions.exe`): Teams' live captions panel through UI Automation, with speaker names; see above |
| Recording | `windows/capture/fn_capture.cpp` (`tools\fn-capture.exe`): the speakers' sound (WASAPI loopback) plus the microphone if asked, piped to ffmpeg; screen with ffmpeg `ddagrab` (GDI as fallback) |
| Pause | Segments for audio and screen, joined on stop |
| Transcription | Bundled whisper.cpp built with Vulkan (falls back to the CPU); the model is downloaded on first use |
| Places | Notes: `Documents\Forge Notes`. Settings: `%APPDATA%\Forge Notes\config`. Models: `%LOCALAPPDATA%\Forge Notes\models` |

Known limits: plugging headphones in or out stops the recording (what was
recorded is kept and transcribed). There are no system-wide shortcuts.

The Dart engine also runs on Linux (audio only), which is how it is tested
locally: `dart compile exe bin/forge_notes_rec.dart -o /tmp/fnr` and run it
with `FORGE_NOTES_STATE`, `FORGE_NOTES_DIR` and `XDG_CONFIG_HOME` pointing at
a scratch folder.
