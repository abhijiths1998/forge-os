// One document's engine: the boxed foundry-engine process and the messages
// to and from it (native/engine/engine.cpp has the other side). No Flutter
// here, so tests drive real engines from plain Dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../doc/language.dart';

/// One rendered square of the document: RGBA, premultiplied.
class Tile {
  Tile(this.slot, this.width, this.height, this.col, this.row, this.twips, this.part, this.pixels);

  /// The engine's name for this tile; negative for a dialog window.
  final int slot;
  final int width, height, col, row, twips, part;
  final Uint8List pixels;
}

/// Splits the engine's output into messages, however it was chunked.
class FrameReader {
  Uint8List _buffer = Uint8List(1 << 21);
  int _start = 0, _end = 0;

  void add(List<int> chunk, void Function(int type, Uint8List body) onFrame) {
    if (_end + chunk.length > _buffer.length) {
      final live = _end - _start;
      var size = _buffer.length;
      while (live + chunk.length > size) {
        size *= 2;
      }
      final next = size == _buffer.length ? _buffer : Uint8List(size);
      next.setRange(0, live, _buffer, _start);
      _buffer = next;
      _start = 0;
      _end = live;
    }
    _buffer.setRange(_end, _end + chunk.length, chunk);
    _end += chunk.length;
    while (_end - _start >= 4) {
      final n = ByteData.sublistView(_buffer, _start, _start + 4).getUint32(0, Endian.host);
      if (_end - _start < 4 + n) break;
      final type = _buffer[_start + 4];
      final body = _buffer.sublist(_start + 5, _start + 4 + n);
      _start += 4 + n;
      onFrame(type, body);
    }
  }
}

Uint8List encodeCommand(List<Object> fields) {
  final out = BytesBuilder();
  for (var i = 0; i < fields.length; i++) {
    if (i > 0) out.addByte(0);
    // A NUL inside a field would cut it in two.
    out.add(utf8.encode('${fields[i]}'.replaceAll('\u0000', '')));
  }
  final body = out.takeBytes();
  final head = ByteData(4)..setUint32(0, body.length, Endian.host);
  return (BytesBuilder()
        ..add(head.buffer.asUint8List())
        ..add(body))
      .takeBytes();
}

/// How the engine is run: its binary, and whether it is boxed.
class EngineSpec {
  const EngineSpec({required this.binary, this.boxed = true});

  final String binary;
  final bool boxed;

  /// Beside the app's own binary in a bundle; FOUNDRY_ENGINE for tests.
  static EngineSpec find() {
    final env = Platform.environment['FOUNDRY_ENGINE'];
    if (env != null && env.isNotEmpty) return EngineSpec(binary: env);
    return EngineSpec(binary: '${File(Platform.resolvedExecutable).parent.path}/foundry-engine');
  }

  /// The command line for a document whose work folder is [work]: in the box
  /// there is no network, and of the user's files only that folder and their
  /// fonts.
  List<String> command(String work, List<String> args) {
    if (!boxed) return [binary, work, ...args];
    final home = Platform.environment['HOME'] ?? '/nonexistent';
    return [
      '/usr/bin/bwrap',
      // Not --die-with-parent: it fires when the *thread* that started bwrap
      // ends, and the Dart VM retires idle threads, which killed engines at
      // random. The engine watches for the app closing its input instead.
      '--unshare-all', '--new-session', '--clearenv',
      '--ro-bind', '/usr', '/usr',
      '--symlink', 'usr/lib', '/lib',
      '--symlink', 'usr/lib', '/lib64',
      '--symlink', 'usr/bin', '/bin',
      '--ro-bind-try', '/etc/fonts', '/etc/fonts',
      // The time zone, for the times on comments and changes.
      '--ro-bind-try', '/etc/localtime', '/etc/localtime',
      '--ro-bind-try', '/etc/libreoffice', '/etc/libreoffice',
      '--ro-bind-try', '/var/cache/fontconfig', '/var/cache/fontconfig',
      '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp',
      '--bind', work, '/work',
      '--ro-bind', binary, '/foundry-engine',
      '--ro-bind-try', '$home/.local/share/fonts', '/work/home/.local/share/fonts',
      '--ro-bind-try', '$home/.fonts', '/work/home/.fonts',
      '--setenv', 'HOME', '/work/home',
      '--setenv', 'PATH', '/usr/bin',
      '--setenv', 'LANG', Platform.environment['LANG'] ?? 'C.UTF-8',
      '--setenv', 'FOUNDRY_LANGUAGE', preferredLanguage(),
      if (Platform.environment['TZ'] != null) ...['--setenv', 'TZ', Platform.environment['TZ']!],
      // The box has no screen. Painting a video makes a player, and GStreamer's
      // sink for the bare display card then looks for one for many seconds,
      // over and over, with the engine stopped meanwhile.
      '--setenv', 'GST_PLUGIN_FEATURE_RANK', 'kmssink:NONE',
      '--chdir', '/work',
      '/foundry-engine', '/work', ...args,
    ];
  }
}

enum DocKind { text, sheet, slides, drawing }

class Engine {
  Engine._(this._process, this.work);

  final Process _process;

  /// The document's private folder; the only place the engine can write.
  final Directory work;

  final _events = StreamController<Map<String, Object?>>.broadcast();
  final _tiles = StreamController<Tile>.broadcast();
  final _replies = <int, Completer<Map<String, Object?>>>{};
  final errors = <String>[];
  int _nextReply = 1;

  /// How many answers have been asked for; each waits for LibreOffice to fall
  /// quiet, so tests watch that the number does not grow with a document.
  int get asked => _nextReply - 1;
  bool exited = false;

  Stream<Map<String, Object?>> get events => _events.stream;
  Stream<Tile> get tiles => _tiles.stream;
  int get pid => _process.pid;
  Future<int> get exitCode => _process.exitCode;

  /// [file] is a name inside [work], or a `private:factory/…` address.
  static Future<Engine> start(EngineSpec spec, Directory work, String file, {String password = '', String filter = ''}) async {
    Directory('${work.path}/home').createSync(recursive: true);
    // Never on the command line, which every program can read in /proc.
    final line = spec.command(work.path, [file]);
    final process = await Process.start(line.first, line.sublist(1));
    final engine = Engine._(process, work);
    engine._listen();
    // With how a plain text file is to be read, if it is one.
    engine.send(['password', password, filter]);
    return engine;
  }

  void _listen() {
    final reader = FrameReader();
    _process.stdout.listen((chunk) => reader.add(chunk, _frame), onError: (_) {});
    _process.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((s) {
      errors.add(s);
      if (errors.length > 50) errors.removeAt(0);
    });
    _process.stdin.done.catchError((_) {});
    _process.exitCode.then((code) {
      exited = true;
      for (final c in _replies.values) {
        c.completeError(StateError('the engine stopped ($code)'));
      }
      _replies.clear();
      if (!_events.isClosed) _events.add({'ev': 'exit', 'code': code});
    });
  }

  void _frame(int type, Uint8List body) {
    if (type == 0x54 /* T */) {
      final head = ByteData.sublistView(body, 0, 28);
      int at(int i) => head.getInt32(i * 4, Endian.host);
      _tiles.add(Tile(at(0), at(1), at(2), at(3), at(4), at(5), at(6), Uint8List.sublistView(body, 28)));
      return;
    }
    final Map<String, Object?> event;
    try {
      event = jsonDecode(utf8.decode(body, allowMalformed: true)) as Map<String, Object?>;
    } catch (_) {
      return;
    }
    final id = event['id'];
    if (id is int && _replies.containsKey(id)) {
      _replies.remove(id)!.complete(event);
    } else if (!_events.isClosed) {
      _events.add(event);
    }
  }

  void send(List<Object> fields) {
    if (exited) return;
    try {
      _process.stdin.add(encodeCommand(fields));
    } catch (_) {}
  }

  Future<Map<String, Object?>> _ask(String command, List<Object> fields,
      {Duration timeout = const Duration(seconds: 60)}) {
    if (exited) return Future.error(StateError('the engine stopped'));
    final id = _nextReply++;
    final c = Completer<Map<String, Object?>>();
    _replies[id] = c;
    send([command, id, ...fields]);
    return c.future.timeout(timeout, onTimeout: () {
      _replies.remove(id);
      throw TimeoutException('the engine did not answer');
    });
  }

  void key(int type, int char, int code) => _input(['key', type, char, code]);
  void mouse(int type, int x, int y, int count, int buttons, int modifiers) =>
      _input(['mouse', type, x, y, count, buttons, modifiers]);

  List<List<Object>>? _held;

  void _input(List<Object> fields) {
    final held = _held;
    held == null ? send(fields) : held.add(fields);
  }

  /// Keeps keys and clicks back until [release], for while a save is being
  /// made ready: what is typed then is neither part of it nor cut in two.
  void hold() => _held ??= [];

  void release() {
    final held = _held;
    _held = null;
    held?.forEach(send);
  }
  /// What is on screen, in pixels of this zoom; [frozenWidth] and
  /// [frozenHeight] are a sheet's columns and rows that stay put beside it.
  void view(int twipsPerTile, int x, int y, int width, int height, [int frozenWidth = 0, int frozenHeight = 0]) =>
      send(['view', twipsPerTile, x, y, width, height, frozenWidth, frozenHeight]);

  /// Runs a LibreOffice command; [args] as {name: (type, value)}.
  void uno(String command, [Map<String, (String, Object)>? args]) {
    final json = args == null
        ? ''
        : jsonEncode({
            for (final e in args.entries) e.key: {'type': e.value.$1, 'value': '${e.value.$2}'},
          });
    send(['uno', command, json, 1]);
  }

  /// `getCommandValues`, as the JSON (or text) it gave.
  Future<String> values(String command) async => (await _ask('values', [command]))['data'] as String? ?? '';

  /// The selection, by MIME type.
  Future<Map<String, String>> copy() async {
    final data = (await _ask('copy', []))['data'];
    return data is Map ? data.cast<String, String>() : {};
  }

  void paste(Map<String, String> data) => send([
        'paste',
        for (final e in data.entries) ...[e.key, e.value]
      ]);

  /// Writes the document as [name] in the work folder; null, or what went
  /// wrong.
  ///
  /// A cell being typed in is saved as it stands and the entry goes on;
  /// [draft] is the formula bar's, not yet in the sheet, saved the same way.
  /// [onResumed] is told that the document now differs from what was written.
  Future<String?> save(String name, String format, [String options = '', String? draft, void Function()? onResumed]) async {
    final r = await _ask('save', [name, format, options, ?draft], timeout: const Duration(minutes: 5));
    if (r['resumed'] == true) onResumed?.call();
    if (r['ok'] == true) return null;
    final e = r['error'] as String? ?? '';
    return e.isEmpty ? 'LibreOffice could not write the file' : e;
  }

  /// Runs one of Foundry's own steps inside the engine, for what LibreOffice
  /// has no command for (native/engine/steps.h), and gives its answer, a line
  /// each. Throws [StepError] with a sentence for the user. A step that
  /// changes the document is the caller's to mark ([DocSession.step] does).
  ///
  /// Charts, in all three apps (the picked one, or the last in view):
  ///   chart.get -> [type, sheet's cells or "", headings, rows…], tabs between
  ///   chart.set type cells table   type: Column, Bar, Line, Area, Pie,
  ///     Scatter; cells: "A1:C4" or ""; table: chart.get's lines joined, or ""
  /// Sheets (the selection, or the block round one cell):
  ///   pivot.fields -> [address, heading…]
  ///   pivot.make row column value function -> [new sheet's name]; columns by
  ///     number from 0, column -1 for none; Sum, Count, Average, Max, Min
  /// Slides:
  ///   anim.add appear|fade (the picked shape), anim.clear, anim.list
  /// Text:
  ///   toc -> ["made"] or ["updated"]
  Future<List<String>> step(String name, [List<Object> args = const []]) async {
    final r = await _ask('step', [name, ...args], timeout: const Duration(minutes: 2));
    final error = r['error'] as String? ?? '';
    if (error.isNotEmpty) throw StepError(error);
    return (r['data'] as List? ?? const []).cast<String>();
  }

  /// One general step (native/engine/steps_api.cpp has the request's shape):
  /// runs [ops] on the open document through LibreOffice's UNO API, in the
  /// engine's own process, and gives the values the "out" ops asked for. With
  /// [undo] it is one step of Undo, taken back if it fails half way. Only the
  /// app's own code may write [ops]: nothing from a document names a method,
  /// service or URL. A user's words go in as values only.
  ///
  /// The sheet being looked at:
  ///   {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'}
  /// The selected cells:
  ///   {'call': ['controller', 'getSelection'], 'let': 'cells'}
  /// A target is a name; a value is only something kept when written
  /// {'\$ref': 'name'} (a string is always text, '\$5' and all).
  /// A number format:
  ///   {'call': ['doc', 'getNumberFormats'], 'let': 'f'},
  ///   {'new': ..} is for what the document makes; a struct is
  ///   {'\$struct': 'com.sun.star.lang.Locale', 'Language': 'en'},
  ///   {'call': ['f', 'addNew', '0.000 "kg"', locale], 'let': 'key'},
  ///   {'set': ['cells', 'NumberFormat', {'\$ref': 'key'}]}
  /// Some objects are changed as a copy and put back: get "Validation" (or
  /// "ConditionalFormat"), change the copy, set it again.
  Future<List<Object?>> api(List<Map<String, Object?>> ops, {String? undo}) async =>
      [for (final line in await step('api', [jsonEncode({'undo': ?undo, 'do': ops})])) jsonDecode(line)];

  Future<void> close() async {
    send(['quit']);
    try {
      await _process.exitCode.timeout(const Duration(seconds: 2));
    } catch (_) {
      kill();
    }
    await _events.close();
    await _tiles.close();
  }

  /// Ends a stuck engine. Killing bwrap alone would leave the boxed process
  /// running; its input closing is what ends that.
  void kill() {
    unawaited(_process.stdin.close().catchError((_) {}));
    _process.kill(ProcessSignal.sigkill);
  }
}

class StepError implements Exception {
  const StepError(this.message);
  final String message;
  @override
  String toString() => message;
}
