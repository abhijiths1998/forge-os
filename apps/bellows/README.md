# Bellows

Voice typing anywhere on Forge OS. Press a shortcut, speak, press it again (or
hold and release), and the words are typed into the focused window. Speech is
recognised on this computer with whisper.cpp.

## Commands

    bellows toggle      start listening, or finish and type
    bellows start       start listening        (hold-to-talk: key press)
    bellows stop        finish and type        (hold-to-talk: key release)
    bellows cancel      throw the recording away (Esc does this while it
                        listens or thinks, on Forge)
    bellows status      idle, listening, thinking, typed, copied or error
    bellows             the settings window

On Forge OS Super+H is `bellows toggle`. For hold to talk, put
`"Super+J" = "hold bellows"` (any free key) under `[keybinds]` in forge.toml.

## What happens to the sound and the words

- The microphone is open only while the pill says Listening.
- The sound stays in memory and goes to whisper on a pipe; no audio file is
  written. Words are never logged or put on a command line.
- If the window changed, the screen locked, or typing isn't possible, the words
  go to the clipboard instead. Bellows never presses Enter by itself; a spoken
  "new line" is typed as Shift+Enter (a space in terminals).
- The only network use is downloading a model, when you press Download.

## Parts

- `linux/runner/main.cc`: the commands, and becoming the listener.
- `linux/runner/typer.cc`: `bellows __type`, the virtual keyboard.
- `lib/controller.dart`: the states; `lib/whisper.dart`: recognition.
- Settings: `~/.config/bellows/settings.json`; models:
  `~/.local/share/bellows/models` (Forge Notes' models are used if there).

## Testing

`flutter test`, and `test/e2e/run.sh` in the private headless desktop (needs
`just build` in `de/`). `BELLOWS_TEST_AUDIO` (16 kHz mono WAV) stands in for
the microphone, `BELLOWS_WHISPER` and `BELLOWS_MODELS` for the recogniser.
