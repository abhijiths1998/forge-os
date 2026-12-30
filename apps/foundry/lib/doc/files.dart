// Files: what can be opened and saved, writing that never loses the old file,
// recent documents, and the recovery copies a crash leaves behind.
import 'dart:convert';
import 'dart:io';
import 'dart:io' as io show FileLock;
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../engine/engine.dart';

String get homeDir => Platform.environment['HOME'] ?? '/';
String _xdg(String variable, String fallback) {
  final v = Platform.environment[variable];
  return v != null && v.startsWith('/') ? v : '$homeDir/$fallback';
}

/// Set by a test, so that each has a state folder of its own.
String? stateHome;

String get stateDir => '${stateHome ?? _xdg('XDG_STATE_HOME', '.local/state')}/foundry';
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

/// Where [path] really is: links followed, its own name kept if it is not
/// there yet.
String realPath(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    try {
      final at = path.lastIndexOf('/');
      return '${Directory(at <= 0 ? '/' : path.substring(0, at)).resolveSymbolicLinksSync()}/${path.substring(at + 1)}';
    } on FileSystemException {
      return path;
    }
  }
}

/// Asked of the system, which knows of read-only disks and access lists too.
bool _writable(String path) => Process.runSync('test', ['-w', path]).exitCode == 0;

String? _ownerOf(String path) {
  final r = Process.runSync('stat', ['-c', '%u', '--', path]);
  return r.exitCode == 0 ? (r.stdout as String).trim() : null;
}

final String _me = (Process.runSync('id', ['-u']).stdout as String).trim();

/// Why the file at [path] is never written over, or null. Writing puts a new
/// file in the old one's place, which would get round its permissions and make
/// it ours.
String? whyReadOnly(String path) {
  final real = realPath(path);
  final folder = File(real).parent.path;
  if (FileSystemEntity.typeSync(real) != FileSystemEntityType.notFound) {
    final owner = _ownerOf(real);
    if (owner != null && owner != _me) return 'This file belongs to another user.';
    if (!_writable(real)) return 'This file is read-only.';
  }
  if (Directory(folder).existsSync() && !_writable(folder)) return 'The folder it is in is read-only.';
  return null;
}

const noRoom = 'There is no room left on the disk. Free some space, or save it somewhere else.';

/// What went wrong while writing, in words for a person.
String plainError(Object e) {
  if (e is FileSystemException) {
    final os = e.osError;
    return switch (os?.errorCode) {
      28 || 122 => noRoom, // ENOSPC, EDQUOT
      1 || 13 => 'Foundry is not allowed to write there.',
      30 => 'That disk can only be read.',
      _ => os == null ? e.message : '${e.message}: ${os.message}',
    };
  }
  final said = '$e'.replaceFirst('Bad state: ', '');
  return said.contains('No space left') || said.contains('quota exceeded') ? noRoom : said;
}

/// Puts [made] at [target] through a new file beside it moved into place, so
/// the old file is whole until the new one is. Permissions, group and extended
/// attributes come over to the new one; a link stays a link.
Future<void> replaceFile(File made, String target) async {
  // Writing through a link changes what it points at, not the link.
  final to = realPath(target);
  if (made.lengthSync() == 0) throw const FileSystemException('The new file came out empty');
  final why = whyReadOnly(to);
  if (why != null) throw FileSystemException(why);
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
      // Not the times: it is a new writing. Some network folders refuse part
      // of this; the permissions are then set alone.
      final kept = Process.runSync('cp', ['--attributes-only', '--preserve=mode,ownership,xattr', '--', to, temp.path]);
      if (kept.exitCode != 0) Process.runSync('chmod', [(old.mode & 0xFFF).toRadixString(8), temp.path]);
    }
    temp.renameSync(to);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
}

/// A file as it was when opened or last written here, to tell whether another
/// program has written to it since.
class FileStamp {
  FileStamp(this.size, this.modified, this.hash);
  final int size, hash;
  DateTime modified;

  /// [path]'s size and time, with the hash of [contents] (the very bytes that
  /// were read or written) or of the file itself. Null if it is not there.
  static Future<FileStamp?> of(String path, {String? contents}) async {
    final stat = File(path).statSync();
    if (stat.type != FileSystemEntityType.file) return null;
    final from = contents ?? path;
    return FileStamp(File(from).lengthSync(), stat.modified, await _hashOf(from));
  }

  /// Whether the file now holds something else. One that is gone does not:
  /// writing it again loses nothing. [look] reads it even when its size and
  /// time are unchanged.
  Future<bool> differs(String path, {bool look = false}) async {
    final stat = File(path).statSync();
    if (stat.type != FileSystemEntityType.file) return false;
    if (stat.size != size) return true;
    if (!look && stat.modified == modified) return false;
    try {
      if (await _hashOf(path) != hash) return true;
    } on FileSystemException {
      return true;
    }
    modified = stat.modified; // Only touched.
    return false;
  }

  /// FNV-1a: a change not meant to hide is what is looked for.
  static Future<int> _hashOf(String path) {
    int sum() {
      var h = 0xcbf29ce484222325;
      final f = File(path).openSync();
      try {
        final chunk = Uint8List(1 << 16);
        while (true) {
          final n = f.readIntoSync(chunk);
          if (n <= 0) return h;
          for (var i = 0; i < n; i++) {
            h = (h ^ chunk[i]) * 0x100000001b3;
          }
        }
      } finally {
        f.closeSync();
      }
    }

    return File(path).lengthSync() > 1 << 23 ? Isolate.run(sum) : Future.sync(sum);
  }

  List<Object> toJson() => [size, modified.microsecondsSinceEpoch, hash];
  static FileStamp? fromJson(Object? j) =>
      j is List && j.length == 3 ? FileStamp(j[0] as int, DateTime.fromMicrosecondsSinceEpoch(j[1] as int), j[2] as int) : null;
}

bool _isProcess(int process, String name) {
  try {
    return File('/proc/$process/comm').readAsStringSync().trim() == name;
  } catch (_) {
    return false;
  }
}

/// How LibreOffice is told to write a PDF.
String pdfOptions({bool comments = false}) => jsonEncode({
      'ExportNotes': {'type': 'boolean', 'value': '$comments'},
      'ExportNotesInMargin': {'type': 'boolean', 'value': 'false'},
    });

/// Who else has a file open.
class LockHolder {
  const LockHolder(this.user, this.host, this.foundry);
  final String user, host;

  /// The process of ours holding it, on this computer.
  final int? foundry;

  String get words => foundry != null
      ? 'It is open in another Foundry window.'
      : 'It is open in another program${user.isEmpty ? '' : ' (by $user${host == Platform.localHostname ? '' : ' on $host'})'}.';
}

/// The lock file LibreOffice and Foundry put beside a document that is open
/// (".~lock.name#"), so that each sees the other's, on network folders too.
class FileLock {
  FileLock._(this.path);

  /// The document, links followed.
  final String path;

  static bool Function(int process) foundryRunning = (p) => _isProcess(p, 'foundry');
  static void Function(File file, String words) writeLock = (file, words) => file.writeAsStringSync(words);
  static bool Function() officeRunning = () {
    try {
      return Directory('/proc').listSync().any((d) {
        final p = int.tryParse(d.path.substring(6));
        return p != null && _isProcess(p, 'soffice.bin');
      });
    } catch (_) {
      return true;
    }
  };

  static String get _user => Platform.environment['USER'] ?? Platform.environment['LOGNAME'] ?? '';

  static File fileFor(String path) {
    final real = File(realPath(path));
    return File('${real.parent.path}/.~lock.${real.path.split('/').last}#');
  }

  /// Who has [path] open besides this run, or null. A lock left by a program
  /// of this computer that is gone is cleared away.
  static LockHolder? holder(String path) {
    final file = fileFor(path);
    final List<String> fields;
    try {
      if (!file.existsSync()) return null;
      // name, user, host, time, where; a comma that is meant has a \ before it.
      fields = RegExp(r'((?:\\.|[^,;\\])*)[,;]')
          .allMatches(utf8.decode(file.readAsBytesSync(), allowMalformed: true))
          .map((m) => m[1]!.replaceAllMapped(RegExp(r'\\(.)'), (e) => e[1]!))
          .toList();
    } on FileSystemException {
      return const LockHolder('', '', null);
    }
    String at(int i) => i < fields.length ? fields[i] : '';
    final user = at(1).isEmpty ? at(0) : at(1), host = at(2);
    final ours = at(4).startsWith('foundry:') ? int.tryParse(at(4).substring(8)) : null;
    if (host != Platform.localHostname) return LockHolder(user, host, null);
    if (ours == pid) return null;
    final gone = ours != null ? !foundryRunning(ours) : at(1) == _user && !officeRunning();
    if (!gone) return LockHolder(user, host, ours);
    try {
      file.deleteSync();
    } on FileSystemException {
      // Left where it is, in a folder that cannot be written.
    }
    return null;
  }

  /// Holds [path] for this run; null if another has it or the folder cannot
  /// be written.
  static FileLock? take(String path) {
    if (holder(path) != null) return null;
    final file = fileFor(path);
    String safe(String s) => s.replaceAllMapped(RegExp(r'[\\,;]'), (m) => '\\${m[0]}');
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    var made = false;
    try {
      if (!file.existsSync()) {
        file.createSync(exclusive: true);
        made = true;
      }
      writeLock(file, 'Foundry,${safe(_user)},${safe(Platform.localHostname)},'
          '${two(now.day)}.${two(now.month)}.${now.year} ${two(now.hour)}:${two(now.minute)},foundry:$pid;');
      return FileLock._(realPath(path));
    } on FileSystemException {
      // A full disk: the empty file left behind would read as another's lock.
      if (made) {
        try {
          file.deleteSync();
        } on FileSystemException {
          // Then it stays.
        }
      }
      return null;
    }
  }

  void release() {
    try {
      final file = fileFor(path);
      if (file.existsSync() && file.readAsStringSync().contains(',foundry:$pid;')) file.deleteSync();
    } on FileSystemException {
      // The next run finds it stale.
    }
  }
}

/// A launch is a window of its own, so each listens for being asked to show a
/// file it holds.
class Windows {
  static String _socket(int process) {
    final run = Platform.environment['XDG_RUNTIME_DIR'];
    return '${run != null && run.startsWith('/') ? run : stateDir}/foundry-$process.sock';
  }

  static InternetAddress _at(int process) => InternetAddress(_socket(process), type: InternetAddressType.unix);

  /// [show] is given the file asked for, and says whether it is open here.
  static Future<ServerSocket?> listen(bool Function(String path) show, {int? as}) async {
    try {
      final at = _socket(as ?? pid);
      File(at).parent.createSync(recursive: true);
      if (FileSystemEntity.typeSync(at) != FileSystemEntityType.notFound) File(at).deleteSync();
      final server = await ServerSocket.bind(_at(as ?? pid), 0);
      server.listen((client) async {
        try {
          final asked = await utf8.decoder.bind(client).transform(const LineSplitter()).first.timeout(const Duration(seconds: 2));
          client.write(show(asked) ? 'yes\n' : 'no\n');
          await client.flush();
        } catch (_) {
        } finally {
          client.destroy();
        }
      });
      return server;
    } catch (_) {
      return null;
    }
  }

  static void gone({int? as}) {
    try {
      File(_socket(as ?? pid)).deleteSync();
    } on FileSystemException {
      // Never made.
    }
  }

  /// Whether the Foundry window of [process] has taken on showing [path].
  static Future<bool> show(int process, String path) async {
    Socket? s;
    try {
      s = await Socket.connect(_at(process), 0, timeout: const Duration(seconds: 2));
      s.write('$path\n');
      await s.flush();
      final answer = await utf8.decoder.bind(s).transform(const LineSplitter()).first.timeout(const Duration(seconds: 3));
      return answer == 'yes';
    } catch (_) {
      return false;
    } finally {
      s?.destroy();
    }
  }
}

/// A document's private folder, kept until it is closed properly.
class Recovery {
  Recovery(this.directory, {this.original, this.title = '', this.copyName, this.time, this.stamp});

  /// [original] as it was when last read or written.
  FileStamp? stamp;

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
    // Locked before it has an owner: until then nobody looks at it.
    final r = Recovery(d)..claim();
    File('${d.path}/owner').writeAsStringSync('$pid');
    return r;
  }

  RandomAccessFile? _lock;

  /// Takes the folder for this run; false if another run has it. The system
  /// lets the lock go when the process ends, however it ends, so no name in a
  /// process list is trusted with another's unsaved work.
  bool claim() {
    if (_lock != null) return true;
    RandomAccessFile? file;
    try {
      file = File('${directory.path}/lock').openSync(mode: FileMode.append);
      file.lockSync(io.FileLock.exclusive);
    } on FileSystemException {
      file?.closeSync();
      return false;
    }
    _lock = file;
    return true;
  }

  void release() {
    _lock?.closeSync();
    _lock = null;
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
      'stamp': stamp?.toJson(),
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
    // Never a folder another run is working in.
    if (!directory.existsSync() || !claim()) return;
    try {
      await directory.delete(recursive: true);
    } catch (_) {}
    release();
  }

  /// Unsaved work of runs that are gone; folders without any are cleared.
  static List<Recovery> left() {
    final out = <Recovery>[];
    if (!root.existsSync()) return out;
    for (final d in root.listSync().whereType<Directory>()) {
      final found = Recovery(d);
      try {
        final owner = int.tryParse(File('${d.path}/owner').readAsStringSync()) ?? 0;
        // Our own are not even opened: closing the file would drop our lock.
        if (owner == pid || !found.claim() || _isFoundry(owner)) continue;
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
            stamp: FileStamp.fromJson(j['stamp']),
            time: DateTime.tryParse(j['time'] as String? ?? '')));
      } catch (_) {
      } finally {
        // Listed, not taken: whoever recovers or discards it claims it then.
        found.release();
      }
    }
    return out..sort((a, b) => (b.time ?? DateTime(0)).compareTo(a.time ?? DateTime(0)));
  }

  static bool _isFoundry(int process) => _isProcess(process, 'foundry');

  /// Taken over by this run.
  /// False if another run got there first, or it is gone.
  bool adopt() {
    if (!claim()) return false;
    File('${directory.path}/owner').writeAsStringSync('$pid');
    return true;
  }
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
