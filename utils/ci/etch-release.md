Etch: Markdown notes that can record a class, meeting or your screen, transcribe it on your computer and add AI notes.

**Windows:** run `EtchSetup-*.exe` (no admin needed), or unzip the portable build and run `etch.exe`. The first time, the app downloads the speech model (~550 MB). For AI notes, install the Claude Code CLI or Ollama.
Windows may warn that the installer is from an unknown publisher (it isn't code-signed): More info > Run anyway.

**Linux:** `tar xzf etch-linux-x64.tar.gz && ./etch-linux-x64/install-linux.sh`. Needs ffmpeg and whisper.cpp; gpu-screen-recorder for screen recording.
