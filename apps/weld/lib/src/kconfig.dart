// KDE Connect keeps per-device plugin settings in QSettings ini files:
// ~/.config/kdeconnect/<device>/<plugin>/config. Two of them have no D-Bus
// setter: the clipboard's automatic sharing and the list of commands this
// computer offers. Writing them and emitting configChanged is what KDE's own
// settings pages do.
import 'dart:convert';
import 'dart:io';

/// A command: one this computer offers to a device, or one a device offers.
class Command {
  const Command(this.key, this.name, this.command);

  final String key;
  final String name;

  /// The shell line; empty for a command the device offers (it keeps it).
  final String command;
}

/// The value of a QSettings ini entry, unquoted and unescaped.
String decodeIniValue(String raw) {
  var s = raw.trim();
  final quoted = s.length >= 2 && s.startsWith('"') && s.endsWith('"');
  if (quoted) s = s.substring(1, s.length - 1);
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c != '\\' || i + 1 == s.length) {
      out.write(c);
      continue;
    }
    final n = s[++i];
    if (n == 'x') {
      var j = i + 1;
      while (j < s.length && j < i + 5 && RegExp(r'[0-9a-fA-F]').hasMatch(s[j])) {
        j++;
      }
      if (j > i + 1) {
        out.writeCharCode(int.parse(s.substring(i + 1, j), radix: 16));
        i = j - 1;
        continue;
      }
    }
    out.write(const {'n': '\n', 't': '\t', 'r': '\r', '0': '\x00'}[n] ?? n);
  }
  var v = out.toString();
  if (v.startsWith('@ByteArray(') && v.endsWith(')')) v = v.substring(11, v.length - 1);
  return v;
}

String encodeIniValue(String value) =>
    '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n').replaceAll('\r', '\\r')}"';

class KdcConfig {
  KdcConfig(this.configHome);

  factory KdcConfig.fromEnvironment() => KdcConfig(
      Platform.environment['XDG_CONFIG_HOME'] ?? '${Platform.environment['HOME']}/.config');

  final String configHome;

  File file(String deviceId, String plugin) => File('$configHome/kdeconnect/$deviceId/$plugin/config');

  /// The [General] group's entries, raw.
  Map<String, String> read(String deviceId, String plugin) {
    final out = <String, String>{};
    try {
      var general = true;
      for (final line in file(deviceId, plugin).readAsLinesSync()) {
        final t = line.trim();
        if (t.startsWith('[')) {
          general = t == '[General]';
        } else if (general) {
          final eq = t.indexOf('=');
          if (eq > 0) out[t.substring(0, eq)] = t.substring(eq + 1);
        }
      }
    } on FileSystemException {
      // Not written yet: the plugin's own defaults.
    }
    return out;
  }

  /// Sets [values] (raw ini text) in [General]; every other line stays.
  void write(String deviceId, String plugin, Map<String, String> values) {
    final f = file(deviceId, plugin);
    final lines = f.existsSync() ? f.readAsLinesSync() : <String>['[General]'];
    var at = lines.indexWhere((l) => l.trim() == '[General]');
    if (at < 0) {
      lines.insert(0, '[General]');
      at = 0;
    }
    for (final e in values.entries) {
      var end = at + 1;
      while (end < lines.length && !lines[end].trim().startsWith('[')) {
        end++;
      }
      var i = at + 1;
      while (i < end && !lines[i].startsWith('${e.key}=')) {
        i++;
      }
      if (i < end) {
        lines[i] = '${e.key}=${e.value}';
      } else {
        lines.insert(at + 1, '${e.key}=${e.value}');
      }
    }
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.weld')..writeAsStringSync('${lines.join('\n')}\n');
    tmp.renameSync(f.path);
  }

  bool autoClipboard(String deviceId) {
    final v = read(deviceId, 'kdeconnect_clipboard');
    // The plugin's own default is on.
    return decodeIniValue(v['autoShare'] ?? v['sendUnknown'] ?? 'true') == 'true';
  }

  /// Passwords (as password managers mark them) are never sent by themselves.
  void setAutoClipboard(String deviceId, bool on) =>
      write(deviceId, 'kdeconnect_clipboard', {'autoShare': '$on', 'sendPassword': 'false'});

  List<Command> commands(String deviceId) {
    final raw = read(deviceId, 'kdeconnect_runcommand')['commands'];
    return raw == null ? const [] : parseCommands(decodeIniValue(raw), (s) => s);
  }

  void setCommands(String deviceId, List<Command> commands) {
    var json = jsonEncode({
      for (final c in commands) c.key: {'name': c.name, 'command': c.command},
    });
    // ASCII only, so no question of how the ini file is decoded.
    json = json.replaceAllMapped(RegExp(r'[^\x20-\x7E]'), (m) {
      return '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}';
    });
    write(deviceId, 'kdeconnect_runcommand', {'commands': encodeIniValue(json)});
  }
}

/// {"key": {"name": …, "command": …}}, as KDE Connect passes command lists.
List<Command> parseCommands(String json, String Function(String) name, {int max = 100}) {
  try {
    final map = jsonDecode(json) as Map<String, dynamic>;
    final out = <Command>[];
    for (final e in map.entries.take(max)) {
      final v = e.value;
      if (v is! Map) continue;
      out.add(Command(e.key, name('${v['name'] ?? ''}'), '${v['command'] ?? ''}'));
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  } catch (_) {
    return const [];
  }
}
