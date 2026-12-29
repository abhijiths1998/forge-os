// Files: what can be opened and saved, writing that never loses the old file,
// recent documents, and the recovery copies a crash leaves behind.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../engine/engine.dart';

String get homeDir => Platform.environment['HOME'] ?? '/';
String _xdg(String variable, String fallback) {
  final v = Platform.environment[variable];
  return v != null && v.startsWith('/') ? v : '$homeDir/$fallback';
}

String get stateDir => '${_xdg('XDG_STATE_HOME', '.local/state')}/foundry';
String get configDir => '${_xdg('XDG_CONFIG_HOME', '.config')}/foundry';

const openExtensions = {
  DocKind.text: ['docx', 'odt', 'doc', 'rtf', 'txt', 'dotx', 'docm', 'ott'],
  DocKind.sheet: ['xlsx', 'ods', 'xls', 'csv', 'xltx', 'xlsm', 'ots'],
  DocKind.slides: ['pptx', 'odp', 'ppt', 'ppsx', 'potx', 'pptm', 'otp'],
};

DocKind? kindOf(String path) {
  final ext = path.split('.').last.toLowerCase();
  for (final e in openExtensions.entries) {
    if (e.value.contains(ext)) return e.key;
  }
  return null;
}

/// Extension to its name, the first being the one offered.
Map<String, String> saveFormats(DocKind kind) => switch (kind) {
      DocKind.text => {
          'docx': 'Word document',
          'docm': 'Word document with macros',
          'odt': 'OpenDocument text',
          'rtf': 'Rich text',
          'doc': 'Word 97–2003',
          'txt': 'Plain text',
        },
      DocKind.sheet => {
          'xlsx': 'Excel workbook',
          'xlsm': 'Excel workbook with macros',
          'ods': 'OpenDocument spreadsheet',
          'csv': 'Comma-separated values',
          'xls': 'Excel 97–2003',
        },
      DocKind.slides => {
          'pptx': 'PowerPoint presentation',
          'pptm': 'PowerPoint presentation with macros',
          'odp': 'OpenDocument presentation',
          'ppt': 'PowerPoint 97–2003',
        },
      DocKind.drawing => {'odg': 'OpenDocument drawing'},
    };

/// What saving as [ext] a document that came as [from] would lose, if
/// anything worth saying.
/// The formats a password can lock. LibreOffice reads it from the filter
/// options, which reach the engine over stdin like everything else.
const lockable = {'docx', 'xlsx', 'pptx', 'docm', 'xlsm', 'pptm', 'doc', 'xls', 'ppt', 'odt', 'ods', 'odp', 'dotx', 'xltx', 'potx', 'ott', 'ots', 'otp'};

String lockOptions(String ext, String password) =>
    password.isEmpty || !lockable.contains(ext) ? '' : ',Password=${password}PASSWORDEND';

String? lossWarning(DocKind kind, String from, String ext) {
  if (ext == 'txt') return 'Plain text keeps only the words: formatting, pictures, tables and comments are left out.';
  if (ext == 'csv') return 'CSV keeps only the values of the sheet you are on: no formulas, formats, charts or other sheets.';
  if (const {'docm', 'xlsm', 'pptm'}.contains(from) && from != ext) {
    return 'The macros in this file will not be in the copy.';
  }
  if (const {'doc', 'xls', 'ppt', 'rtf'}.contains(ext) && from != ext) {
    return 'This old format cannot hold everything newer documents can; some formatting may change.';
  }
  if (const {'odt', 'ods', 'odp'}.contains(from) && const {'docx', 'xlsx', 'pptx'}.contains(ext)) {
    return 'Some formatting from the OpenDocument file may look different in the Office format.';
  }
  return null;
}

/// Puts [made] at [target] through a new file beside it moved into place, so
/// the old file is whole until the new one is.
Future<void> replaceFile(File made, String target) async {
  var to = target;
  // Writing through a link changes what it points at, not the link.
  if (FileSystemEntity.typeSync(to, followLinks: false) == FileSystemEntityType.link) {
    to = File(to).resolveSymbolicLinksSync();
  }
  if (made.lengthSync() == 0) throw const FileSystemException('The new file came out empty');
  final temp = File('$to.${Random().nextInt(1 << 32).toRadixString(16)}.part');
  try {
    final out = temp.openSync(mode: FileMode.writeOnly);
    try {
      final input = made.openSync();
      try {
        while (true) {
          final chunk = input.readSync(1 << 20);
          if (chunk.isEmpty) break;
          out.writeFromSync(chunk);
        }
      } finally {
        input.closeSync();
      }
      out.flushSync();
    } finally {
      out.closeSync();
    }
    final old = File(to).statSync();
    if (old.type == FileSystemEntityType.file) {
      Process.runSync('chmod', [(old.mode & 0xFFF).toRadixString(8), temp.path]);
    }
    temp.renameSync(to);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
}

/// A document's private folder, kept until it is closed properly.
class Recovery {
  Recovery(this.directory, {this.original, this.title = '', this.copyName, this.time});

  final Directory directory;
  String? original;
  String title;
  String? copyName;
  DateTime? time;

  static Directory get root => Directory('$stateDir/recovery');

  static Future<Recovery> create() async {
    root.createSync(recursive: true);
    Process.runSync('chmod', ['700', root.path]);
    final d = root.createTempSync('doc-');
    File('${d.path}/owner').writeAsStringSync('$pid');
    return Recovery(d);
  }

  /// Copies a file in under a name of our own (the engine never sees the
  /// user's folders).
  Future<String> bringIn(String source) async {
    final ext = source.contains('.') ? source.split('.').last.toLowerCase() : '';
    final safe = RegExp(r'^[a-z0-9]{1,8}$').hasMatch(ext) ? ext : 'bin';
    final name = 'in-${Random().nextInt(1 << 32).toRadixString(16)}.$safe';
    await File(source).copy('${directory.path}/$name');
    Process.runSync('chmod', ['600', '${directory.path}/$name']);
    return name;
  }

  Future<void> describe({String? original, required String title}) async {
    this.original = original;
    this.title = title;
    if (!directory.existsSync()) return;
    File('${directory.path}/meta.json').writeAsStringSync(jsonEncode({
      'original': original,
      'title': title,
      'copy': copyName,
      'time': DateTime.now().toIso8601String(),
    }));
  }

  void discardCopy() {
    final name = copyName;
    copyName = null;
    if (name != null) {
      final f = File('${directory.path}/$name');
      if (f.existsSync()) f.deleteSync();
    }
  }

  Future<void> remove() async {
    try {
      if (directory.existsSync()) await directory.delete(recursive: true);
    } catch (_) {}
  }

  /// Unsaved work of runs that are gone; folders without any are cleared.
  static List<Recovery> left() {
    final out = <Recovery>[];
    if (!root.existsSync()) return out;
    for (final d in root.listSync().whereType<Directory>()) {
      try {
        final owner = int.tryParse(File('${d.path}/owner').readAsStringSync()) ?? 0;
        if (owner == pid || _isFoundry(owner)) continue;
        final meta = File('${d.path}/meta.json');
        final j = meta.existsSync() ? jsonDecode(meta.readAsStringSync()) as Map<String, dynamic> : const <String, dynamic>{};
        final copy = j['copy'];
        if (copy is! String || copy.contains('/') || !File('${d.path}/$copy').existsSync()) {
          d.deleteSync(recursive: true);
          continue;
        }
        out.add(Recovery(d,
            original: j['original'] as String?,
            title: j['title'] as String? ?? 'Untitled',
            copyName: copy,
            time: DateTime.tryParse(j['time'] as String? ?? '')));
      } catch (_) {}
    }
    return out..sort((a, b) => (b.time ?? DateTime(0)).compareTo(a.time ?? DateTime(0)));
  }

  static bool _isFoundry(int process) {
    try {
      return File('/proc/$process/comm').readAsStringSync().trim() == 'foundry';
    } catch (_) {
      return false;
    }
  }

  /// Taken over by this run.
  void adopt() => File('${directory.path}/owner').writeAsStringSync('$pid');
}

class Recent {
  static File get _file => File('$stateDir/recent.json');

  static List<String> list() {
    try {
      return [
        for (final p in jsonDecode(_file.readAsStringSync()) as List)
          if (p is String && File(p).existsSync()) p
      ];
    } catch (_) {
      return [];
    }
  }

  static void add(String path) => _write([path, ...list().where((p) => p != path)].take(24).toList());
  static void remove(String path) => _write(list().where((p) => p != path).toList());

  static void _write(List<String> paths) {
    try {
      _file.parent.createSync(recursive: true);
      _file.writeAsStringSync(jsonEncode(paths));
    } catch (_) {}
  }
}
