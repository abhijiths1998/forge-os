// Where Etch keeps things, on Linux and on Windows. Pure dart:io, so
// both the app and the Windows engine (bin/etch_rec.dart) use it.
//
//                 Linux                              Windows
// notes           ~/Documents/Forge Notes            Documents\Forge Notes
// settings        ~/.config/etch/config       %APPDATA%\Etch\config
// models, tools   ~/.local/share/etch         %LOCALAPPDATA%\Etch
// live state      $XDG_RUNTIME_DIR/etch       %LOCALAPPDATA%\Etch\run
//
// The last three are used under their Forge Notes names ("forge-notes",
// "Forge Notes") where those are already there.
import 'dart:convert';
import 'dart:io';

import 'package:forge_ui/legacy.dart';
import 'package:path/path.dart' as p;

final bool isWin = Platform.isWindows;
final Map<String, String> _env = Platform.environment;

/// The NVIDIA API key: the one saved in Settings, else $NVIDIA_API_KEY.
/// (Same order as etch-rec. A function: configFile is declared below.)
String? nvidiaApiKey() {
  final saved = readKv(File(configFile))['nvidia_api_key'] ?? '';
  if (saved.isNotEmpty) return saved;
  final env = _env['NVIDIA_API_KEY'] ?? '';
  return env.isEmpty ? null : env;
}

final String home = _env[isWin ? 'USERPROFILE' : 'HOME'] ?? (isWin ? r'C:\' : '/');

String _documents() {
  if (isWin) {
    // The real Documents folder, which OneDrive or the user may have moved.
    try {
      // PowerShell prints it as UTF-8, so non-English folder names survive.
      final r = Process.runSync('powershell', [
        '-NoProfile',
        '-Command',
        '[Console]::OutputEncoding = [Text.Encoding]::UTF8; [Environment]::GetFolderPath("MyDocuments")',
      ], stdoutEncoding: utf8);
      final d = '${r.stdout}'.trim();
      if (d.isNotEmpty && Directory(d).existsSync()) return d;
    } catch (_) {}
    return p.join(home, 'Documents');
  }
  try {
    final r = Process.runSync('xdg-user-dir', ['DOCUMENTS']);
    final d = '${r.stdout}'.trim();
    if (r.exitCode == 0 && d.isNotEmpty && d != home) return d;
  } catch (_) {}
  return p.join(home, 'Documents');
}

// The user's own folder: it keeps the name it has always had.
final String notesRoot = _env['FORGE_NOTES_DIR'] ?? p.join(_documents(), 'Forge Notes');

// Etch's own folders: under the names they had when this was Forge Notes, if
// that is where they already are (see forge_ui/legacy.dart).
String _own(String base) => appPath(base, isWin ? 'Etch' : 'etch', isWin ? 'Forge Notes' : 'forge-notes');

final String configFile = p.join(
    _own(isWin
        ? _env['APPDATA'] ?? p.join(home, 'AppData', 'Roaming')
        : _env['XDG_CONFIG_HOME'] ?? p.join(home, '.config')),
    'config');

final String _localAppData = _env['LOCALAPPDATA'] ?? p.join(home, 'AppData', 'Local');

final String dataDir = _own(isWin ? _localAppData : _env['XDG_DATA_HOME'] ?? p.join(home, '.local', 'share'));

final String stateDir = _env['FORGE_NOTES_STATE'] ??
    (isWin
        ? p.join(dataDir, 'run')
        : _own(_env['XDG_RUNTIME_DIR'] ??
            appPath('/tmp', 'etch-${_env['UID'] ?? ''}', 'forge-notes-${_env['UID'] ?? ''}')));

/// key=value lines, as in the config and a recording's meta file.
Map<String, String> readKv(File f) {
  final m = <String, String>{};
  if (!f.existsSync()) return m;
  for (final l in f.readAsLinesSync()) {
    final i = l.indexOf('=');
    if (i > 0 && !l.startsWith('#')) m[l.substring(0, i).trim()] = l.substring(i + 1).trim();
  }
  return m;
}

/// Whether the recorder is running. On Windows the capture helper touches
/// run\alive every 100 ms while it records (a PID check would need a
/// subprocess every second); on Linux the PID is checked.
bool recorderAlive(String pid) {
  if (isWin) {
    final f = File(p.join(stateDir, 'alive'));
    try {
      return DateTime.now().difference(f.lastModifiedSync()).inSeconds < 4;
    } catch (_) {
      return false;
    }
  }
  return pid.isNotEmpty && Directory('/proc/$pid').existsSync();
}

/// A program on PATH (with Windows' .exe/.cmd/.bat), or null.
String? which(String name) {
  final exts = isWin ? ['.exe', '.cmd', '.bat', ''] : [''];
  for (final dir in (_env['PATH'] ?? '').split(isWin ? ';' : ':')) {
    if (dir.isEmpty) continue;
    for (final e in exts) {
      final f = p.join(dir, '$name$e');
      if (File(f).existsSync()) return f;
    }
  }
  return null;
}
