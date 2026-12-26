// How the widgets' files are read and written: two writers (the shell and the
// Widgets app), so changes re-read under a lock and go in by rename; a file
// that can't be read is moved aside, never written over.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Where the files live. Set in tests.
class WidgetPaths {
  static String? configOverride, dataOverride;

  static String _xdg(String name, String fallback) {
    final v = Platform.environment[name];
    return v != null && v.isNotEmpty ? v : '${Platform.environment['HOME'] ?? ''}/$fallback';
  }

  static String get config => configOverride ?? _xdg('XDG_CONFIG_HOME', '.config');
  static String get data => dataOverride ?? _xdg('XDG_DATA_HOME', '.local/share');

  /// What you typed into widgets (tasks, notes), and the focus timer.
  static String get content => '$data/forge/widgets';
}

typedef _ChmodC = Int32 Function(Pointer<Utf8>, Uint32);
typedef _Chmod = int Function(Pointer<Utf8>, int);
final _Chmod _chmod = DynamicLibrary.process().lookupFunction<_ChmodC, _Chmod>('chmod');

void chmod(String path, int mode) {
  final p = path.toNativeUtf8();
  try {
    _chmod(p, mode);
  } finally {
    malloc.free(p);
  }
}

/// Replaces [file] by rename. [private]: only its owner reads it (0600, in a
/// 0700 folder).
void writeByRename(File file, String text, {bool private = false}) {
  _folder(file, private);
  final tmp = File('${file.path}.$pid.tmp');
  if (private) {
    tmp.createSync();
    chmod(tmp.path, 384); // 0600, before anything is in it
  }
  tmp.writeAsStringSync(text, flush: true);
  tmp.renameSync(file.path);
}

void _folder(File file, bool private) {
  if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
  if (private) chmod(file.parent.path, 448); // 0700
}

/// Runs [body] while no other writer of [file] does.
T locked<T>(File file, T Function() body, {bool private = false}) {
  _folder(file, private);
  final lock = File('${file.path}.lock').openSync(mode: FileMode.append);
  try {
    lock.lockSync(FileLock.blockingExclusive);
    return body();
  } finally {
    lock.closeSync();
  }
}

/// Moves a file nobody can read out of the way, as `name.bad` (or `.bad.1`…).
/// False if it couldn't be moved: then it must not be written over.
bool setAside(File file) {
  var to = '${file.path}.bad';
  for (var i = 1; File(to).existsSync(); i++) {
    to = '${file.path}.bad.$i';
  }
  try {
    file.renameSync(to);
    stderr.writeln('${file.path}: unreadable, kept as $to');
    return true;
  } on FileSystemException catch (e) {
    stderr.writeln('${file.path}: unreadable and can\'t be moved: $e');
    return false;
  }
}

/// Calls [changed] when [file] is written, replaced or removed.
Object? watchFile(File file, void Function() changed) {
  try {
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    final name = file.path;
    return file.parent.watch().listen((e) {
      if (e.path == name || (e is FileSystemMoveEvent && e.destination == name)) changed();
    });
  } catch (e) {
    stderr.writeln('${file.path}: not watched: $e');
    return null;
  }
}
