#!/bin/sh
# Installs this Etch build for the current user (no root):
# ~/.local/share/etch/app (or the Forge Notes folder), commands in ~/.local/bin, a menu entry.
# Needs: gtk3, ffmpeg, whisper.cpp (whisper-cli), jq, curl; optional
# gpu-screen-recorder (screen), mpv, claude or ollama (AI notes).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
data="${XDG_DATA_HOME:-$HOME/.local/share}"
# The folder this app had as Forge Notes is used where it is (models and all).
app_path() {  # $1 = base, $2 = new name, $3 = old name
  if [ ! -e "$1/$2" ] && [ ! -L "$1/$2" ] && { [ -e "$1/$3" ] || [ -L "$1/$3" ]; }; then
    printf '%s\n' "$1/$3"
  else
    printf '%s\n' "$1/$2"
  fi
}
dest="$(app_path "$data" etch forge-notes)/app"
rm -rf "$dest"
mkdir -p "$dest" "$HOME/.local/bin" "$data/applications" "$data/icons/hicolor/scalable/apps"
cp -r "$here"/. "$dest"/
ln -sf "$dest/etch" "$HOME/.local/bin/etch"
ln -sf "$dest/etch-rec" "$HOME/.local/bin/etch-rec"
# The old commands stay; the old menu entry and icon (ours) are replaced.
ln -sf "$dest/etch" "$HOME/.local/bin/forge-notes"
ln -sf "$dest/etch-rec" "$HOME/.local/bin/forge-notes-rec"
rm -f "$data/applications/org.forgeos.notes.desktop" "$data/icons/hicolor/scalable/apps/org.forgeos.notes.svg"
cp "$here/org.forgeos.etch.svg" "$data/icons/hicolor/scalable/apps/"
sed -e "s|^Exec=etch-rec |Exec=$dest/etch-rec |" -e "s|^Exec=etch\$|Exec=$dest/etch|" \
  "$here/org.forgeos.etch.desktop" >"$data/applications/org.forgeos.etch.desktop"
command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" 2>/dev/null || true
echo "Installed. Open Etch from your app menu, or run: etch"
command -v whisper-cli >/dev/null || echo "Note: transcription needs whisper.cpp (whisper-cli) on PATH."
command -v ffmpeg >/dev/null || echo "Note: recording needs ffmpeg."
