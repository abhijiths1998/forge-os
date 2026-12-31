// What the window knows, all of it from utils/publish.sh: the window itself
// checks, signs and uploads nothing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Runs utils/publish.sh with [args] and gives each line it prints to [line].
typedef Script = Future<int> Function(List<String> args, void Function(String) line);

Script scriptIn(String checkout) => (args, line) async {
  final home = Platform.environment['HOME'] ?? '';
  final process = await Process.start(
    'bash',
    ['$checkout/utils/publish.sh', ...args],
    environment: {'PATH': '${Platform.environment['PATH']}:$home/.cargo/bin'},
  );
  await process.stdin.close();
  Future<void> read(Stream<List<int>> from) =>
      from.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).forEach(line);
  await Future.wait([read(process.stdout), read(process.stderr)]);
  return process.exitCode;
};

/// What the one button does now.
enum Next { setUp, push, build, building, publish, done, unknown }

class Publisher extends ChangeNotifier {
  Publisher(this.script, {this.every = const Duration(seconds: 30)});

  final Script script;
  final Duration every;

  /// What `publish.sh status --json` last said.
  Map<String, dynamic>? status;
  String? version;

  /// The command that is running, in words.
  String? working;
  String progress = '';

  /// How much of the upload is done, 0 to 1; null while nobody can say.
  double? part;

  /// How long the step in [progress] has been going on.
  Duration get since => _step.elapsed;
  final _step = Stopwatch();
  Timer? _second;
  String? error;
  final List<String> log = [];

  Timer? _timer;

  String text(String key) => status?[key] as String? ?? '';
  bool flag(String key) => status?[key] as bool? ?? false;
  List<String> get versions => [for (final v in status?['versions'] as List? ?? []) '$v'];

  Next get step {
    if (status == null) return Next.unknown;
    if (flag('published')) return Next.done;
    if (!flag('setup')) return Next.setUp;
    if (!flag('pushed')) return Next.push;
    return switch (text('build')) {
      'none' || 'failed' => Next.build,
      'running' => Next.building,
      'ready' => Next.publish,
      _ => Next.unknown,
    };
  }

  Future<void> refresh() async {
    final said = StringBuffer();
    final errors = <String>[];
    final code = await script(['status', '--json', ?version], (l) {
      // The JSON is the only thing on several lines that starts with a brace.
      if (said.isNotEmpty || l.startsWith('{')) {
        said.writeln(l);
      } else {
        errors.add(l);
      }
    });
    try {
      if (code != 0) throw const FormatException();
      status = jsonDecode(said.toString()) as Map<String, dynamic>;
      version = text('version').isEmpty ? null : text('version');
    } on FormatException {
      error = errors.isEmpty ? 'The state could not be read.' : errors.last;
    }
    _timer?.cancel();
    if (step == Next.building) _timer = Timer(every, refresh);
    notifyListeners();
  }

  Future<void> choose(String v) {
    version = v;
    error = null;
    return refresh();
  }

  /// Build, wait, sign (the password is asked for then), publish, check.
  Future<void> all() => _run('Publishing $version', ['auto', '$version']);

  Future<void> publish() => _run('Publishing $version', ['$version', '--yes']);

  Future<void> _run(String what, List<String> args) async {
    if (working != null) return;
    working = what;
    progress = '';
    part = null;
    error = null;
    log.clear();
    _step
      ..reset()
      ..start();
    _second = Timer.periodic(const Duration(seconds: 1), (_) => notifyListeners());
    notifyListeners();
    var said = '';
    final code = await script(args, (l) {
      log.add(l);
      if (l.startsWith('==> ')) {
        progress = l.substring(4);
        _step.reset();
        final done = RegExp(r'(\d+) of (\d+) MB done$').firstMatch(l);
        final all = done == null ? 0 : int.parse(done[2]!);
        part = all == 0 ? null : (int.parse(done![1]!) / all).clamp(0.0, 1.0);
      }
      // What release.sh and publish.sh say when they stop.
      final stop = RegExp(r'^(release|publish|publish helper|rekindle-release): (.*)').firstMatch(l);
      if (stop != null) said = stop[2]!;
      notifyListeners();
    });
    working = null;
    _second?.cancel();
    _step.stop();
    if (code != 0) {
      error = said.isNotEmpty ? said : (log.isNotEmpty ? log.last : 'It stopped without saying why.');
    }
    await refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _second?.cancel();
    super.dispose();
  }
}
