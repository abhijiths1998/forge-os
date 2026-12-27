// The panel's line to the brain: `striker serve`, one JSON object a line each
// way.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

abstract class Core {
  Stream<Map<String, dynamic>> get events;
  void send(Map<String, Object?> message);
  void close();
}

class ProcessCore implements Core {
  ProcessCore() {
    _start();
  }

  final _events = StreamController<Map<String, dynamic>>();
  Process? _process;
  final _waiting = <String>[];
  bool _closed = false;

  /// Beside the panel, unless told otherwise.
  static String get program {
    final env = Platform.environment['STRIKER_CORE'];
    if (env != null && env.isNotEmpty) return env;
    final beside = '${File(Platform.resolvedExecutable).parent.path}/striker';
    return File(beside).existsSync() ? beside : 'striker';
  }

  Future<void> _start() async {
    try {
      final p = await Process.start(program, ['serve']);
      if (_closed) {
        p.kill();
        return;
      }
      _process = p;
      p.stderr.drain<void>();
      p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        try {
          final m = jsonDecode(line);
          if (m is Map<String, dynamic> && !_closed) _events.add(m);
        } catch (_) {}
      }, onDone: () {
        _process = null;
        if (!_closed) _events.add({'type': 'message', 'kind': 'error', 'text': 'Striker stopped. Close the panel and open it again.'});
      });
      _waiting.forEach(p.stdin.writeln);
      _waiting.clear();
    } on ProcessException {
      _events.add({'type': 'message', 'kind': 'error', 'text': 'I couldn\'t start Striker\'s engine ($program).'});
    }
  }

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  @override
  void send(Map<String, Object?> message) {
    final line = jsonEncode(message);
    final p = _process;
    p == null ? _waiting.add(line) : p.stdin.writeln(line);
  }

  @override
  void close() {
    _closed = true;
    // Its stdin closing is what tells it to stop.
    _process?.stdin.close();
  }
}
