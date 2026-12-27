// Tongs' own data, in $XDG_DATA_HOME/tongs and readable only by you: the
// pins (their contents, so they outlive the history), the recently used
// emoji and symbols, and the chosen skin tone.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'history.dart';

const maxRecent = 36;

/// FNV-1a, to tell two contents apart.
String contentKey(List<int> bytes) {
  var h = 0xcbf29ce484222325;
  for (final b in bytes) {
    h = (h ^ b) * 0x100000001b3;
  }
  return '${h.toUnsigned(63).toRadixString(16)}-${bytes.length}';
}

class Pin {
  Pin(this.key, this.kind, this.preview, this.mime) : lower = preview.toLowerCase();

  final String key;
  final ClipKind kind;
  final String preview;
  final String lower;
  final String mime;

  Map<String, Object> toJson() => {'key': key, 'kind': kind.name, 'preview': preview, 'mime': mime};
}

String defaultDataDir() {
  final env = Platform.environment;
  final data = env['XDG_DATA_HOME'];
  return '${data != null && data.startsWith('/') ? data : '${env['HOME']}/.local/share'}/tongs';
}

class Store {
  Store([String? dir]) : dir = dir ?? defaultDataDir();

  final String dir;

  List<Pin> pins = [];
  List<String> recentEmoji = [];
  List<String> recentSymbols = [];

  /// 0 none, 1-5 light to dark.
  int tone = 0;

  File get _pinsFile => File('$dir/pins.json');
  File get _stateFile => File('$dir/state.json');
  File contentFile(String key) => File('$dir/pins/$key');

  Object? _read(File f) {
    try {
      return jsonDecode(f.readAsStringSync());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  void load() {
    pins = [];
    if (_read(_pinsFile) case final List<dynamic> list) {
      for (final p in list) {
        if (p case {'key': final String key, 'kind': final String kind, 'preview': final String preview, 'mime': final String mime}) {
          final k = ClipKind.values.asNameMap()[kind];
          // The key names a file: nothing but what contentKey makes.
          if (k != null && RegExp(r'^[0-9a-f]+-\d+$').hasMatch(key)) pins.add(Pin(key, k, preview, mime));
        }
      }
    }
    if (_read(_stateFile) case final Map<String, dynamic> s) {
      recentEmoji = [...(s['emoji'] as List? ?? []).whereType<String>()];
      recentSymbols = [...(s['symbols'] as List? ?? []).whereType<String>()];
      tone = ((s['tone'] as num?)?.toInt() ?? 0).clamp(0, 5);
    }
  }

  /// Writes [bytes] to [file], which only you can ever read: the file is
  /// made private while still empty, then filled and moved into place.
  Future<void> _write(File file, List<int> bytes) async {
    final parent = file.parent;
    if (!parent.existsSync()) parent.createSync(recursive: true);
    final tmp = File('${file.path}.new');
    tmp.writeAsBytesSync(const []);
    final r = await Process.run('chmod', ['700', dir, parent.path]);
    final r2 = await Process.run('chmod', ['600', tmp.path]);
    if (r.exitCode != 0 || r2.exitCode != 0) {
      tmp.deleteSync();
      throw FileSystemException('could not make private', file.path);
    }
    tmp.writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(file.path);
  }

  Future<void> _savePins() => _write(_pinsFile, utf8.encode(jsonEncode([for (final p in pins) p.toJson()])));

  Future<void> saveState() =>
      _write(_stateFile, utf8.encode(jsonEncode({'emoji': recentEmoji, 'symbols': recentSymbols, 'tone': tone})));

  Future<void> pin(Uint8List content, ClipKind kind, String preview, String mime) async {
    final key = contentKey(content);
    if (pins.any((p) => p.key == key)) return;
    await _write(contentFile(key), content);
    pins.insert(0, Pin(key, kind, preview, mime));
    await _savePins();
  }

  Future<void> unpin(Pin pin) async {
    pins.removeWhere((p) => p.key == pin.key);
    await _savePins();
    final f = contentFile(pin.key);
    if (f.existsSync()) f.deleteSync();
  }

  Uint8List? content(Pin pin) {
    try {
      return contentFile(pin.key).readAsBytesSync();
    } on FileSystemException {
      return null;
    }
  }

  Future<void> used(List<String> recent, String value) async {
    recent
      ..remove(value)
      ..insert(0, value);
    if (recent.length > maxRecent) recent.removeRange(maxRecent, recent.length);
    await saveState();
  }
}
