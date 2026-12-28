// The core (core/, stockpile-core): one process, JSON lines each way.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

typedef Json = Map<String, dynamic>;

/// An error the core reported, in words fit to show.
class CoreError implements Exception {
  CoreError(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class Backend {
  /// Sends a command; [onProgress] gets what arrives before the answer.
  Future<dynamic> ask(String cmd, [Json args = const {}, void Function(Json)? onProgress]);

  /// The system's folder chooser; null when closed.
  Future<String?> pickFolder(String title);

  void dispose() {}
}

class CoreBackend extends Backend {
  CoreBackend([String? program]) : _program = program ?? _find();

  static const _pick = MethodChannel('forge/pick');

  final String _program;
  final _waiting = <int, (Completer<dynamic>, void Function(Json)?)>{};
  Future<Process>? _process;
  int _next = 0;

  /// STOCKPILE_CORE, else beside the app (installed), else on PATH.
  static String _find() {
    final env = Platform.environment['STOCKPILE_CORE'];
    if (env != null && env.isNotEmpty) return env;
    final beside = '${File(Platform.resolvedExecutable).parent.path}/stockpile-core';
    return File(beside).existsSync() ? beside : 'stockpile-core';
  }

  Future<Process> _start() async {
    final p = await Process.start(_program, const []);
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_line);
    p.stderr.drain<void>().ignore();
    p.exitCode.then((code) {
      _process = null;
      final left = [..._waiting.values];
      _waiting.clear();
      for (final (done, _) in left) {
        done.completeError(CoreError('Stockpile\'s core stopped unexpectedly (code $code).'));
      }
    }).ignore();
    return p;
  }

  void _line(String line) {
    final Json m;
    try {
      m = jsonDecode(line) as Json;
    } on FormatException {
      return;
    }
    final id = m['id'];
    final job = _waiting[id];
    if (job == null) return;
    if (m.containsKey('progress')) {
      job.$2?.call(m['progress'] as Json);
      return;
    }
    _waiting.remove(id);
    if (m.containsKey('err')) {
      job.$1.completeError(CoreError('${m['err']}'));
    } else {
      job.$1.complete(m['ok']);
    }
  }

  @override
  Future<dynamic> ask(String cmd, [Json args = const {}, void Function(Json)? onProgress]) async {
    final Process p;
    try {
      p = await (_process ??= _start());
    } on ProcessException {
      _process = null;
      throw CoreError('Stockpile\'s core ($_program) could not be started.');
    }
    final id = ++_next;
    final done = Completer<dynamic>();
    _waiting[id] = (done, onProgress);
    p.stdin.writeln(jsonEncode({...args, 'id': id, 'cmd': cmd}));
    return done.future;
  }

  @override
  Future<String?> pickFolder(String title) => _pick.invokeMethod<String>('folder', title);

  @override
  void dispose() {
    // Closing its input lets it finish the file in hand and stop.
    _process?.then((p) => p.stdin.close()).ignore();
  }
}
