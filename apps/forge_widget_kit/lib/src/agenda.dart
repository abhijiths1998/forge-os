// Forge Calendar's own files (~/.local/share/forgeos/calendar), read and never
// written: the events that are on or coming.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:forge_calendar/ics.dart';

import 'files.dart';

class Agenda extends ChangeNotifier {
  Agenda(this.dir) {
    load();
    _watch();
  }

  static Agenda? _instance;
  static Agenda get instance => _instance ??= Agenda(Directory('${WidgetPaths.data}/forgeos/calendar'));

  final Directory dir;
  StreamSubscription<FileSystemEvent>? _watcher;
  Timer? _later;
  List<CalEvent> _events = [];

  void _watch() {
    if (_watcher != null || !dir.existsSync()) return;
    try {
      _watcher = dir.watch().listen((_) {
        // A sync writes several files: read once they've all landed.
        _later?.cancel();
        _later = Timer(const Duration(milliseconds: 500), () {
          load();
          notifyListeners();
        });
      });
    } catch (e) {
      stderr.writeln('${dir.path}: not watched: $e');
    }
  }

  void load() {
    final events = <CalEvent>[];
    var calendars = const <dynamic>[];
    try {
      calendars = jsonDecode(File('${dir.path}/calendars.json').readAsStringSync()) as List<dynamic>;
    } catch (_) {
      // No calendar yet.
    }
    for (final c in calendars) {
      if (c is! Map || c['visible'] == false || c['id'] is! String) continue;
      try {
        events.addAll(parseIcs(File('${dir.path}/${c['id']}.ics').readAsStringSync(), c['id'] as String));
      } catch (_) {}
    }
    _events = events;
    _watch();
  }

  /// Occurrences not yet over, within [days], soonest first; a day's all-day
  /// events lead it.
  List<Occurrence> upcoming(DateTime now, {int days = 60}) {
    // The calendar may have been opened for the first time since.
    if (_watcher == null && dir.existsSync()) load();
    final to = DateTime(now.year, now.month, now.day + days);
    final out = [
      for (final e in _events)
        for (final o in e.between(now, to))
          if (o.end.isAfter(now)) o,
    ];
    DateTime day(Occurrence o) {
      final s = o.start.isBefore(now) ? now : o.start;
      return DateTime(s.year, s.month, s.day);
    }

    out.sort((a, b) {
      final d = day(a).compareTo(day(b));
      if (d != 0) return d;
      if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
      return a.start.compareTo(b.start);
    });
    return out;
  }

  @override
  void dispose() {
    _later?.cancel();
    _watcher?.cancel();
    super.dispose();
  }
}
