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

class Setup extends ChangeNotifier {
  Setup([this.run = runProgram]);
  final Runner run;

  final state = {for (final s in SetupStep.values) s: SetupState.checking};
  /// Why a step was skipped or failed.
  final note = <SetupStep, String>{};
  final chosen = {SetupStep.flathub: true, SetupStep.codecs: true, SetupStep.extras: false};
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

  void choose(SetupStep step, bool on) {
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
    _changed();
  }

  Future<bool> _offline() async {
    final (code, lines) = await _output('nmcli', ['networking', 'connectivity', 'check']);
    // Without an answer, try: the step reports its own failure.
    return code == 0 && lines.any((l) => const {'none', 'limited', 'portal'}.contains(l.trim()));
  }

  void _set(SetupStep step, SetupState to, [String? why]) {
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
      final todo = SetupStep.values.where((s) => chosen[s]! && state[s] != SetupState.done).toList();
      if (todo.isNotEmpty && await _offline()) {
        for (final s in todo) {
          _set(s, SetupState.skipped, 'Skipped: there is no internet connection. Connect, then press Finish setup again.');
        }
      } else {
        if (todo.contains(SetupStep.flathub)) await _addFlathub();
        await _install(todo.where((s) => s != SetupStep.flathub).toList());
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

  /// One pamac run for everything, so the password is asked for once.
  Future<void> _install(List<SetupStep> steps) async {
    if (steps.isEmpty) return;
    List<String> packages(SetupStep s) => s == SetupStep.codecs ? codecPackages : extraPackages;
    final wanted = <String>[];
    for (final s in steps) {
      wanted.addAll(await _missing(packages(s)));
      _set(s, SetupState.working);
    }
    final lines = <String>[];
    // As Bloomery installs: pamac asks for the password itself.
    await run('pamac', ['install', ...wanted, '--no-confirm'], (l) {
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
  if (has(['not authorized', 'authentication', 'not permitted'])) {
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
