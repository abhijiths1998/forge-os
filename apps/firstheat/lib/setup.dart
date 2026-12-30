// What "Finish setup" does: looks at what is already there, then adds what
// was chosen and is missing.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Runs a program, giving its output line by line, and returns its exit code.
typedef Runner = Future<int> Function(String command, List<String> args, void Function(String line) onLine);

Future<int> runProgram(String command, List<String> args, void Function(String line) onLine) async {
  try {
    final p = await Process.start(command, args, environment: {'LC_ALL': 'C.UTF-8'});
    unawaited(p.stdin.close());
    // pamac redraws its progress lines with \r.
    Future<void> read(Stream<List<int>> s) =>
        s.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).forEach(onLine);
    await Future.wait([read(p.stdout), read(p.stderr)]);
    return await p.exitCode;
  } on ProcessException catch (e) {
    onLine(e.message);
    return 127;
  }
}

const codecPackages = ['gst-plugins-good', 'gst-plugins-bad', 'gst-plugins-ugly', 'gst-libav'];
const extraPackages = ['gnome-text-editor', 'file-roller', 'loupe', 'papers', 'gnome-calculator', 'gparted', 'seahorse'];
const flathubRepo = 'https://flathub.org/repo/flathub.flatpakrepo';

enum SetupStep { flathub, codecs, extras }

enum SetupState { checking, missing, done, working, skipped, failed }

/// The key of the NVIDIA driver in [Setup.state]; the groups use their ids.
const nvidiaKey = 'nvidia';

const gamingId = 'gaming';

/// A group of programs from forge-groups' list.
class Group {
  const Group(this.id, this.name, this.description, this.packages);
  final String id, name, description;
  /// From every source together.
  final List<String> packages;
}

const groupsFile = '/usr/share/forge/groups.json';

/// The groups that can be added; none when the list isn't there or is broken.
List<Group> loadGroups([String? path]) {
  try {
    final file = File(path ?? Platform.environment['FORGE_GROUPS'] ?? groupsFile);
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    return [
      for (final g in (json['groups'] as List).cast<Map<String, dynamic>>())
        Group(g['id'] as String, g['name'] as String, g['description'] as String,
            [for (final list in (g['packages'] as Map).values) ...(list as List).cast<String>()]),
    ];
  } catch (_) {
    return const [];
  }
}

/// Whether [name] is a program on PATH.
bool onPath(String name) =>
    (Platform.environment['PATH'] ?? '').split(':').any((dir) => dir.isNotEmpty && File('$dir/$name').existsSync());

/// Setup chose a light computer (tier 1 or 2). An updated computer only
/// learned its tier and is offered everything as before.
bool lightTier([String path = '/etc/forge/tier.json']) {
  try {
    final json = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    return (json['tier'] as int) <= 2 && json['chosen_by'] != 'update';
  } catch (_) {
    return false;
  }
}

/// What `forge-nvidia status` said about the card.
class Nvidia {
  const Nvidia({required this.name, required this.supported, required this.ready, this.tested = ''});
  final String name, tested;
  final bool supported, ready;
}

/// How much is downloaded; [partly] when some of it could not be asked about.
typedef DownloadSize = ({int bytes, bool partly});

/// Bytes as pacman counts them.
String sizeText(int bytes) => bytes >= 1 << 30
    ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
    : '${(bytes / (1 << 20)).ceil()} MB';

class Setup extends ChangeNotifier {
  Setup([this.run = runProgram, this.groups = const []]);
  final Runner run;
  final List<Group> groups;

  /// Keyed by [SetupStep], a group's id, or [nvidiaKey] (only there when a
  /// card was found without a working driver).
  late final state = <Object, SetupState>{
    for (final s in SetupStep.values) s: SetupState.checking,
    for (final g in groups) g.id: SetupState.checking,
  };
  /// Why a step was skipped or failed.
  final note = <Object, String>{};
  late final chosen = <Object, bool>{
    SetupStep.flathub: true,
    SetupStep.codecs: true,
    SetupStep.extras: false,
    for (final g in groups) g.id: false,
  };
  /// The download of each group that isn't installed; null: not known.
  final sizes = <String, DownloadSize?>{};
  Nvidia? nvidia;
  bool busy = false;
  /// The installer's last line, while it works.
  String progress = '';
  /// How the last "Finish setup" went.
  String? result;
  bool _closed = false;

  void _changed() {
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  void choose(Object step, bool on) {
    chosen[step] = on;
    _changed();
  }

  Future<(int, List<String>)> _output(String command, List<String> args) async {
    final lines = <String>[];
    final code = await run(command, args, lines.add);
    return (code, lines);
  }

  Future<bool> _hasFlathub() async {
    // Both the system's remotes and this user's.
    final (code, lines) = await _output('flatpak', ['remotes', '--columns=name']);
    return code == 0 && lines.any((l) => l.trim() == 'flathub');
  }

  /// The packages of [wanted] that aren't installed.
  Future<List<String>> _missing(List<String> wanted) async {
    final (code, lines) = await _output('pacman', ['-T', ...wanted]);
    if (code == 0) return [];
    final missing = wanted.where((w) => lines.any((l) => l.trim() == w)).toList();
    // pacman itself failed: nothing is known to be there.
    return missing.isEmpty ? wanted : missing;
  }

  Future<void> check() async {
    state[SetupStep.flathub] = await _hasFlathub() ? SetupState.done : SetupState.missing;
    state[SetupStep.codecs] = (await _missing(codecPackages)).isEmpty ? SetupState.done : SetupState.missing;
    state[SetupStep.extras] = (await _missing(extraPackages)).isEmpty ? SetupState.done : SetupState.missing;
    for (final g in groups) {
      state[g.id] = (await _missing(g.packages)).isEmpty ? SetupState.done : SetupState.missing;
    }
    await _checkNvidia();
    _changed();
  }

  Future<void> _checkNvidia() async {
    final (code, lines) = await _output('forge-nvidia', ['status']);
    if (code != 0) return;
    try {
      final j = jsonDecode(lines.lastWhere((l) => l.startsWith('{'))) as Map<String, dynamic>;
      if (j['found'] != true) return;
      nvidia = Nvidia(
        name: j['name'] as String,
        supported: j['supported'] == true,
        ready: j['ready'] == true,
        tested: (j['tested'] as String? ?? '').split('-').first,
      );
    } catch (_) {
      return; // Not an answer: nothing is offered.
    }
    final n = nvidia!;
    if (!n.supported) return;
    if (!n.ready) {
      state[nvidiaKey] = SetupState.missing;
      chosen.putIfAbsent(nvidiaKey, () => false);
    } else if (state.containsKey(nvidiaKey)) {
      state[nvidiaKey] = SetupState.done;
    }
  }

  /// What [check] found, then the download sizes, which take longer.
  Future<void> start() async {
    await check();
    for (final g in groups) {
      if (_closed) return;
      if (state[g.id] == SetupState.done) continue;
      sizes[g.id] = await _size(g.packages);
      _changed();
    }
  }

  /// Asks pacman what installing [wanted] would download, with what they need.
  Future<DownloadSize?> _size(List<String> wanted) async {
    var targets = await _missing(wanted);
    var partly = false;
    for (var attempt = 0; attempt < 2 && targets.isNotEmpty; attempt++) {
      final (code, lines) = await _output('pacman', ['-Sp', '--needed', '--print-format', '%s', ...targets]);
      if (code == 0) {
        final bytes = lines.fold(0, (sum, l) => sum + (int.tryParse(l.trim()) ?? 0));
        return (bytes: bytes, partly: partly);
      }
      // One unknown name fails the whole question: ask again without it.
      const unknown = 'error: target not found: ';
      final gone = {for (final l in lines) if (l.startsWith(unknown)) l.substring(unknown.length).trim()};
      if (gone.isEmpty) break;
      targets = targets.where((t) => !gone.contains(t)).toList();
      partly = true;
    }
    return null;
  }

  Future<bool> _offline() async {
    final (code, lines) = await _output('nmcli', ['networking', 'connectivity', 'check']);
    // Without an answer, try: the step reports its own failure.
    return code == 0 && lines.any((l) => const {'none', 'limited', 'portal'}.contains(l.trim()));
  }

  void _set(Object step, SetupState to, [String? why]) {
    state[step] = to;
    why == null ? note.remove(step) : note[step] = why;
    _changed();
  }

  Future<void> finish() async {
    if (busy) return;
    busy = true;
    result = null;
    note.clear();
    _changed();
    try {
      await check();
      final todo = <Object>[...SetupStep.values, nvidiaKey, for (final g in groups) g.id]
          .where((s) => state.containsKey(s) && chosen[s]! && state[s] != SetupState.done)
          .toList();
      if (todo.isNotEmpty && await _offline()) {
        for (final s in todo) {
          _set(s, SetupState.skipped, 'Skipped: there is no internet connection. Connect, then press Finish setup again.');
        }
      } else {
        if (todo.contains(SetupStep.flathub)) await _addFlathub();
        // The driver first, so that the games find it.
        if (todo.contains(nvidiaKey)) await _installNvidia();
        await _install(todo.where((s) => s != SetupStep.flathub && s != nvidiaKey).toList());
      }
      final left = todo.where((s) => state[s] != SetupState.done).length;
      result = todo.isEmpty
          ? 'Everything you chose is already set up.'
          : left == 0
              ? 'Setup is done.'
              : 'Finished, but $left of ${todo.length} ${todo.length == 1 ? 'step' : 'steps'} did not happen. See above.';
    } finally {
      busy = false;
      progress = '';
      _changed();
    }
  }

  void _line(String line) {
    if (line.trim().isEmpty) return;
    progress = line.trim();
    _changed();
  }

  Future<void> _addFlathub() async {
    _set(SetupStep.flathub, SetupState.working);
    final lines = <String>[];
    final code = await run('flatpak', ['remote-add', '--user', '--if-not-exists', 'flathub', flathubRepo], (l) {
      lines.add(l);
      _line(l);
    });
    code == 0 ? _set(SetupStep.flathub, SetupState.done) : _set(SetupStep.flathub, SetupState.failed, explain(lines));
  }

  /// forge-nvidia does the driver: it isn't a plain install.
  Future<void> _installNvidia() async {
    _set(nvidiaKey, SetupState.working);
    final lines = <String>[];
    final code = await run('pkexec', ['forge-nvidia', 'install'], (l) {
      lines.add(l);
      _line(l);
    });
    await _checkNvidia();
    if (code == 0 && state[nvidiaKey] == SetupState.done) return _set(nvidiaKey, SetupState.done);
    // forge-nvidia's last line says what happened; 126 is pkexec's refusal.
    final last = lines.lastWhere((l) => l.trim().isNotEmpty, orElse: () => '').trim();
    _set(
        nvidiaKey,
        SetupState.failed,
        code == 126 || last.toLowerCase().contains('not authorized')
            ? 'Nothing was installed: the password was not given.'
            : last.isEmpty
                ? 'It did not finish. Try again.'
                : last);
  }

  /// One pamac run for everything, so the password is asked for once.
  Future<void> _install(List<Object> steps) async {
    if (steps.isEmpty) return;
    List<String> packages(Object s) => switch (s) {
          SetupStep.codecs => codecPackages,
          SetupStep.extras => extraPackages,
          _ => groups.firstWhere((g) => g.id == s).packages,
        };
    final wanted = <String>[];
    for (final s in steps) {
      wanted.addAll(await _missing(packages(s)));
      _set(s, SetupState.working);
    }
    final lines = <String>[];
    // As Bloomery installs: pamac asks for the password itself.
    await run('pamac', ['install', ...wanted, '--no-confirm'], (l) {
      // Outside a terminal it says it can't ask there; the desktop asks.
      if (l.contains('textual authentication agent')) return;
      lines.add(l);
      _line(l);
    });
    for (final s in steps) {
      // What is installed now says more than the exit code.
      (await _missing(packages(s))).isEmpty ? _set(s, SetupState.done) : _set(s, SetupState.failed, explain(lines));
    }
  }
}

/// A failed command's output in plain words.
String explain(List<String> lines) {
  final all = lines.join('\n').toLowerCase();
  bool has(List<String> words) => words.any(all.contains);
  // pamac names its authentication agent every time, also when all is well.
  if (has(['not authorized', 'authorization failed', 'authentication failed', 'not permitted'])) {
    return 'Nothing was installed: the password was not given.';
  }
  if (has(['could not resolve', "couldn't resolve", 'failed to retrieve', 'failed to download', 'unable to load', 'network is unreachable', 'timed out'])) {
    return 'The download failed. Check the internet connection and try again.';
  }
  if (has(['unable to lock', 'db.lck'])) return 'Another install is running. Try again when it has finished.';
  if (has(['target not found'])) return 'A package was not found in the software sources. Update the system in Bloomery, then try again.';
  if (has(['no space left', 'not enough free'])) return 'There is not enough free space on the disk.';
  if (has(['no such file or directory'])) return 'A program needed for this is not installed.';
  final last = lines.lastWhere((l) => l.trim().isNotEmpty, orElse: () => '').trim();
  return last.isEmpty ? 'It did not finish. Try again.' : 'It did not finish: $last';
}
