// Where Forge Notes keeps things, on Linux and on Windows. Pure dart:io, so
// both the app and the Windows engine (bin/forge_notes_rec.dart) use it.
//
//                 Linux                              Windows
// notes           ~/Documents/Forge Notes            Documents\Forge Notes
// settings        ~/.config/forge-notes/config       %APPDATA%\Forge Notes\config
// models, tools   ~/.local/share/forge-notes         %LOCALAPPDATA%\Forge Notes
// live state      $XDG_RUNTIME_DIR/forge-notes       %LOCALAPPDATA%\Forge Notes\run
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

final bool isWin = Platform.isWindows;
final Map<String, String> _env = Platform.environment;

/// The NVIDIA API key: the one saved in Settings, else $NVIDIA_API_KEY.
/// (Same order as forge-notes-rec. A function: configFile is declared below.)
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

final String notesRoot = _env['FORGE_NOTES_DIR'] ?? p.join(_documents(), 'Forge Notes');

final String configFile = isWin
    ? p.join(_env['APPDATA'] ?? p.join(home, 'AppData', 'Roaming'), 'Forge Notes', 'config')
    : p.join(_env['XDG_CONFIG_HOME'] ?? p.join(home, '.config'), 'forge-notes', 'config');

final String _localAppData = _env['LOCALAPPDATA'] ?? p.join(home, 'AppData', 'Local');

final String dataDir = isWin
    ? p.join(_localAppData, 'Forge Notes')
    : p.join(_env['XDG_DATA_HOME'] ?? p.join(home, '.local', 'share'), 'forge-notes');

final String stateDir = _env['FORGE_NOTES_STATE'] ?? (isWin
    ? p.join(_localAppData, 'Forge Notes', 'run')
    : p.join(_env['XDG_RUNTIME_DIR'] ?? '/tmp/forge-notes-${_env['UID'] ?? ''}', 'forge-notes'));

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
