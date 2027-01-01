// What Mettle knows and can ask for. All of it comes from `forge-assistant`,
// `forge-models` and `striker engine`, as JSON.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class Answer {
  const Answer(this.code, [this.out = '', this.err = '']);
  final int code;
  final String out, err;

  /// What a failed command said, in one piece.
  String get said => '$err\n$out'.trim();
}

/// The programs on this computer; tests give their own.
class Programs {
  Future<Answer> run(String program, List<String> args) async {
    try {
      final r = await Process.run(program, args);
      return Answer(r.exitCode, '${r.stdout}', '${r.stderr}');
    } on ProcessException catch (e) {
      return Answer(127, '', '$program: ${e.message}');
    }
  }

  /// Lines as they come; cancelling the subscription ends the program.
  Stream<String> lines(String program, List<String> args) {
    Process? process;
    var dropped = false;
    late final StreamController<String> out;
    out = StreamController<String>(
      onListen: () async {
        try {
          final p = process = await Process.start(program, args);
          if (dropped) p.kill();
          p.stderr.drain<void>();
          await out.addStream(p.stdout.transform(utf8.decoder).transform(const LineSplitter()));
        } on ProcessException {
          // Nothing comes; the caller says so.
        }
        await out.close();
      },
      onCancel: () {
        dropped = true;
        process?.kill();
      },
    );
    return out.stream;
  }

  /// Another app, on its own.
  Future<bool> open(String program, [List<String> args = const []]) async {
    try {
      await Process.start(program, args, mode: ProcessStartMode.detached);
      return true;
    } on ProcessException {
      return false;
    }
  }
}

Map<String, dynamic>? parse(String text) {
  try {
    final v = jsonDecode(text);
    return v is Map<String, dynamic> ? v : null;
  } on FormatException {
    return null;
  }
}

/// The two colibri models of before: offered to nobody, kept where installed.
const oldModels = ['medium', 'large'];
bool isOld(String id) => oldModels.contains(id);

/// forge-models' words for a model this computer runs well enough to suggest.
const _well = ['runs-fast', 'runs-well'];

/// A path as people write it, with ~ for the home folder.
String short(String path) {
  final home = Platform.environment['HOME'];
  return home != null && home.isNotEmpty && path.startsWith('$home/') ? '~${path.substring(home.length)}' : path;
}

/// "31.3 GB": 1024-based, as forge-assistant says it.
String gb(num bytes) {
  if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
  if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).round()} MB';
  return '${(bytes / 1024).round()} KB';
}

const runningPhases = ['queued', 'downloading', 'copying', 'verifying', 'engine'];

class Mettle extends ChangeNotifier {
  Mettle(this.programs, {this.every = const Duration(seconds: 1)});
  final Programs programs;
  final Duration every;

  Map<String, dynamic>? check, status, engine;

  /// How each listed model would run here, by id: forge-models' answer. Empty
  /// when it could not be asked.
  Map<String, Map<String, dynamic>> fits = const {};

  /// Every model of the database with its fit here, and the computer it was
  /// worked out for.
  List<Map<String, dynamic>> library = const [];
  Map<String, dynamic>? computer;

  /// Why nothing can be shown, or what the last thing asked for said.
  String? broken, message;
  bool messageIsError = false;

  /// The speed test: what is happening, then the measured result.
  String? speed;
  String? speedOf;
  StreamSubscription<String>? _speed;

  Timer? _timer;
  int _ticks = 0;
  bool _disposed = false;

  String get phase => status?['phase'] as String? ?? 'none';
  bool get working => runningPhases.contains(phase);
  Map<String, dynamic> get installed => (status?['installed'] as Map?)?.cast<String, dynamic>() ?? const {};
  String? get active => status?['assistant'] as String?;
  Map<String, dynamic> choice(String id) =>
      (check?['choices']?[id] as Map?)?.cast<String, dynamic>() ?? row(id) ?? const {};
  Map<String, dynamic>? row(String id) => library.where((m) => m['id'] == id).firstOrNull;
  String name(String id) => id == 'none'
      ? 'No model'
      : (installed[id]?['name'] as String?) ?? choice(id)['name'] as String? ?? id;

  /// The models on offer, in models.json's order, the suggested one first.
  List<String> get offered {
    final list = [for (final id in (check?['list'] as List? ?? const [])) id as String];
    final first = suggested;
    return [?first, ...list.where((id) => id != first)];
  }

  /// The default if this computer runs it well enough, else the best listed
  /// one that it does, else none (also when nothing is known about fit). One
  /// whose refusals were removed is only ever the user's own pick.
  String? get suggested {
    final list = [for (final id in (check?['list'] as List? ?? const [])) id as String];
    final preferred = check?['default'] as String?;
    for (final id in [?preferred, ...list]) {
      if (list.contains(id) && choice(id)['refusals_removed'] != true && _well.contains(fits[id]?['at_best']?['fit'])) return id;
    }
    return null;
  }

  Future<void> _askFits() async {
    final r = await programs.run('forge-models', ['fit', '--json']);
    final report = r.code == 0 ? parse(r.out) : null;
    computer = (report?['computer'] as Map?)?.cast<String, dynamic>();
    library = [for (final m in (report?['library'] as List? ?? const [])) (m as Map).cast<String, dynamic>()];
    fits = {
      for (final m in (report?['models'] as List? ?? const [])) (m as Map)['id'] as String: m.cast<String, dynamic>(),
    };
  }

  /// Looks at the computer again: memory that was freed, a card that came.
  Future<void> recheck() async {
    await _askFits();
    await refresh(everything: true);
  }

  /// Which of Striker's models a choice is.
  String _engineName(String id) => isOld(id) ? id : 'model';

  /// The installed model whose speed can be tested: Striker knows only the one
  /// named in mind.conf among those llama.cpp runs.
  String? get testable {
    bool usable(String id) =>
        installed[id] != null && installed[id]['connected'] != false && installed[id]['missing'] != true;
    if (active != null && usable(active!)) return active;
    return oldModels.where(usable).firstOrNull;
  }

  Future<void> start() async {
    await _askFits();
    await refresh(everything: true);
    if (!_disposed) _timer = Timer.periodic(every, (_) => _tick());
  }

  bool _asking = false;
  Future<void> _tick() async {
    _ticks++;
    // Often while something moves, now and then otherwise.
    if (_asking || (!working && _ticks % 3 != 0)) return;
    await refresh();
  }

  Future<void> refresh({bool everything = false}) async {
    _asking = true;
    final before = '$phase ${installed.keys.join()} $active';
    final s = await programs.run('forge-assistant', ['status', '--json']);
    final parsed = s.code == 0 ? parse(s.out) : null;
    if (parsed == null) {
      broken = 'forge-assistant didn\'t answer. ${s.said}';
    } else {
      status = parsed;
      broken = null;
    }
    if (parsed != null && (everything || check == null || before != '$phase ${installed.keys.join()} $active')) {
      final c = await programs.run('forge-assistant', ['check', '--json']);
      check = c.code == 0 ? parse(c.out) : null;
      if (check == null) broken = 'This computer couldn\'t be checked. ${c.said}';
    }
    final e = await programs.run('striker', ['engine', 'status']);
    engine = e.code == 0 ? parse(e.out.trim()) : null;
    _asking = false;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// One command of forge-assistant; what it says is shown.
  Future<bool> ask(List<String> args, {bool quiet = false}) async {
    final r = await programs.run('forge-assistant', args);
    messageIsError = r.code != 0;
    message = r.code == 0 && quiet ? null : r.said;
    await refresh(everything: true);
    return r.code == 0;
  }

  /// forge-assistant's look at the places, for [dir] too, and with a model of
  /// the database [id] among the models.
  Future<Map<String, dynamic>?> measure([String? dir, String? id]) async {
    final r = await programs.run('forge-assistant', [
      'check',
      '--json',
      if (id != null && row(id) != null) ...['--model', id],
      if (dir != null) ...['--dir', dir],
    ]);
    return r.code == 0 ? parse(r.out) : null;
  }

  Future<Map<String, dynamic>?> removeList(String id) async {
    final r = await programs.run('forge-assistant', ['remove', id, '--list', '--json']);
    return r.code == 0 ? parse(r.out) : null;
  }

  Future<void> stop() async {
    unawaited(_speed?.cancel());
    _speed = null;
    speed = null;
    final r = await programs.run('striker', ['engine', 'stop']);
    if (r.code != 0) {
      message = parse(r.out.trim())?['error'] as String? ?? r.said;
      messageIsError = true;
    }
    await refresh();
  }

  bool get testing => _speed != null;

  /// Has the model write a short answer and keeps what was measured.
  void testSpeed(String id) {
    if (testing) return;
    speedOf = id;
    speed = 'Loading ${name(id)}...';
    var done = false;
    _speed = programs
        .lines('striker', ['engine', 'speed', _engineName(id)])
        .listen(
          (line) {
            final v = parse(line);
            if (v == null) return;
            if (v['error'] != null) {
              speed = '${v['error']}';
              done = true;
            } else if (v['state'] == 'loading') {
              speed = 'Loading ${name(id)}, ${v['loading_seconds'] ?? 0} s...';
            } else if (v['state'] == 'done' && v['tokens_per_second'] != null) {
              final load = (v['load_seconds'] as num?) ?? 0;
              speed =
                  '${name(id)}, measured just now: ${v['tokens_per_second']} tokens a second, '
                  'first word after ${v['first_token_seconds']} s'
                  '${load > 0 ? ', loaded in $load s' : ''}.';
              done = true;
            } else {
              speed = 'Writing a short answer...';
            }
            _changed();
          },
          onDone: () {
            _speed = null;
            if (!done) speed = 'The test didn\'t run: Striker gave no result.';
            refresh();
          },
        );
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _speed?.cancel();
    super.dispose();
  }
}
