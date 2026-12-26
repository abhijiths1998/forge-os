// The focus timer: one for the whole desktop, whichever widget shows it. The
// file holds when the running phase ends, not a count, so it goes on through a
// shell restart and a suspend.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'files.dart';

enum FocusPhase { work, rest }

class FocusState {
  const FocusState({this.phase = FocusPhase.work, this.endsAt, this.left, this.workMinutes = 25, this.restMinutes = 5, this.rounds = 0, this.day = ''});
  final FocusPhase phase;

  /// Set while running.
  final DateTime? endsAt;

  /// Set while paused part way.
  final Duration? left;
  final int workMinutes, restMinutes;

  /// Work phases finished on [day].
  final int rounds;
  final String day;

  bool get running => endsAt != null;
  bool get started => running || left != null;
  Duration get length => Duration(minutes: phase == FocusPhase.work ? workMinutes : restMinutes);

  Duration remaining(DateTime now) {
    if (endsAt == null) return left ?? length;
    final d = endsAt!.difference(now);
    return d.isNegative ? Duration.zero : d;
  }

  factory FocusState.fromJson(Map<String, dynamic> j) {
    int n(String k, int d) => j[k] is num ? (j[k] as num).toInt() : d;
    return FocusState(
      phase: j['phase'] == 'break' ? FocusPhase.rest : FocusPhase.work,
      endsAt: j['endsAt'] is num ? DateTime.fromMillisecondsSinceEpoch(n('endsAt', 0)) : null,
      left: j['left'] is num ? Duration(seconds: n('left', 0)) : null,
      workMinutes: n('work', 25).clamp(1, 600),
      restMinutes: n('break', 5).clamp(1, 600),
      rounds: n('rounds', 0),
      day: j['day'] is String ? j['day'] as String : '',
    );
  }

  Map<String, dynamic> toJson() => {
        'phase': phase == FocusPhase.work ? 'work' : 'break',
        if (endsAt != null) 'endsAt': endsAt!.millisecondsSinceEpoch,
        if (left != null) 'left': left!.inSeconds,
        'work': workMinutes,
        'break': restMinutes,
        'rounds': rounds,
        'day': day,
      };
}

String _day(DateTime t) => '${t.year}-${t.month}-${t.day}';

class FocusTimer extends ChangeNotifier {
  FocusTimer({File? file, DateTime Function()? clock})
      : file = file ?? File('${WidgetPaths.content}/focus.json'),
        clock = clock ?? DateTime.now {
    _watcher = watchFile(this.file, reload) as StreamSubscription<FileSystemEvent>?;
    state = _read() ?? const FocusState();
  }

  static FocusTimer? _instance;
  static FocusTimer get instance => _instance ??= FocusTimer();

  final File file;
  final DateTime Function() clock;
  StreamSubscription<FileSystemEvent>? _watcher;
  Timer? _end;
  void Function(FocusPhase ended, FocusState next)? _notify;
  late FocusState state;

  /// Rounds finished today.
  int get roundsToday => state.day == _day(clock()) ? state.rounds : 0;

  FocusState? _read() {
    try {
      final j = jsonDecode(file.readAsStringSync());
      if (j is Map<String, dynamic>) return FocusState.fromJson(j);
    } catch (_) {}
    return null;
  }

  /// The program that announces the end of a phase (the shell) calls this
  /// once; it also catches up on one that ended while it wasn't running.
  void arm(void Function(FocusPhase ended, FocusState next) notify) {
    _notify = notify;
    check();
  }

  void reload() {
    final s = _read();
    if (s == null || jsonEncode(s.toJson()) == jsonEncode(state.toJson())) return;
    state = s;
    _wait();
    notifyListeners();
  }

  void _change(FocusState? Function(FocusState s) apply) {
    final before = jsonEncode(state.toJson());
    try {
      locked(file, () {
        final was = _read() ?? const FocusState();
        final next = apply(was);
        state = next ?? was;
        if (next != null) writeByRename(file, jsonEncode(next.toJson()), private: true);
      }, private: true);
    } catch (e) {
      stderr.writeln('${file.path}: $e');
    }
    _wait();
    if (jsonEncode(state.toJson()) != before) notifyListeners();
  }

  /// Wakes at the end; and every few seconds before it, as a timer doesn't
  /// count the time the machine sleeps.
  void _wait() {
    _end?.cancel();
    _end = null;
    if (_notify == null || !state.running) return;
    final left = state.remaining(clock());
    _end = Timer(left < const Duration(seconds: 10) ? left : const Duration(seconds: 10), check);
  }

  /// Moves on if the running phase is over.
  void check() {
    // Not over yet: nothing to read or write (the file is watched).
    if (!state.running || clock().isBefore(state.endsAt!)) {
      _wait();
      return;
    }
    FocusPhase? ended;
    DateTime? at;
    _change((s) {
      final now = clock();
      if (!s.running || now.isBefore(s.endsAt!)) return null;
      ended = s.phase;
      at = s.endsAt;
      return _next(s, finished: true);
    });
    // Hours later it is no longer news.
    if (ended != null && clock().difference(at!) < const Duration(hours: 1)) _notify?.call(ended!, state);
  }

  /// The phase after [s], not yet started.
  FocusState _next(FocusState s, {required bool finished}) {
    final today = _day(clock());
    final rounds = (s.day == today ? s.rounds : 0) + (finished && s.phase == FocusPhase.work ? 1 : 0);
    return FocusState(
      phase: s.phase == FocusPhase.work ? FocusPhase.rest : FocusPhase.work,
      workMinutes: s.workMinutes,
      restMinutes: s.restMinutes,
      rounds: rounds,
      day: today,
    );
  }

  void start(int workMinutes, int restMinutes) => _change((s) {
        if (s.running) return null;
        // A paused phase goes on as it was set; a new one takes this widget's.
        final work = s.left != null ? s.workMinutes : workMinutes, rest = s.left != null ? s.restMinutes : restMinutes;
        final length = Duration(minutes: s.phase == FocusPhase.work ? work : rest);
        return FocusState(phase: s.phase, endsAt: clock().add(s.left ?? length), workMinutes: work, restMinutes: rest, rounds: s.rounds, day: s.day);
      });

  void pause() => _change((s) => !s.running
      ? null
      : FocusState(phase: s.phase, left: s.remaining(clock()), workMinutes: s.workMinutes, restMinutes: s.restMinutes, rounds: s.rounds, day: s.day));

  void skip() => _change((s) => _next(s, finished: false));

  /// Back to the start of a work phase.
  void reset() => _change((s) => FocusState(workMinutes: s.workMinutes, restMinutes: s.restMinutes, rounds: s.rounds, day: s.day));

  @override
  void dispose() {
    _end?.cancel();
    _watcher?.cancel();
    super.dispose();
  }
}
