#!/bin/sh
# Installs this Forge Notes build for the current user (no root):
# ~/.local/share/forge-notes/app, commands in ~/.local/bin, a menu entry.
# Needs: gtk3, ffmpeg, whisper.cpp (whisper-cli), jq, curl; optional
# gpu-screen-recorder (screen), mpv, claude or ollama (AI notes).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
data="${XDG_DATA_HOME:-$HOME/.local/share}"
dest="$data/forge-notes/app"
rm -rf "$dest"
mkdir -p "$dest" "$HOME/.local/bin" "$data/applications" "$data/icons/hicolor/scalable/apps"
cp -r "$here"/. "$dest"/
ln -sf "$dest/forge-notes" "$HOME/.local/bin/forge-notes"
ln -sf "$dest/forge-notes-rec" "$HOME/.local/bin/forge-notes-rec"
cp "$here/org.forgeos.notes.svg" "$data/icons/hicolor/scalable/apps/"
sed -e "s|^Exec=forge-notes-rec |Exec=$dest/forge-notes-rec |" -e "s|^Exec=forge-notes\$|Exec=$dest/forge-notes|" \
  "$here/org.forgeos.notes.desktop" >"$data/applications/org.forgeos.notes.desktop"
command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" 2>/dev/null || true
echo "Installed. Open Forge Notes from your app menu, or run: forge-notes"
command -v whisper-cli >/dev/null || echo "Note: transcription needs whisper.cpp (whisper-cli) on PATH."
command -v ffmpeg >/dev/null || echo "Note: recording needs ffmpeg."
