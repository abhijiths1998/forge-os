// When Daymark next has something to do, and how far reminders have got.
//
// While its window is closed Daymark waits in a small process with no Flutter
// (linux/runner/waiting.cc), which can't read calendars. So the app leaves it
// the answer in <data>/daymark/wake: the next moment it must run, and the time
// up to which reminders were delivered, both in milliseconds since 1970.
import 'dart:io';

import 'ics.dart';

/// A reminder older than this when Daymark gets to it is left out: the days
/// around the present it has always looked at.
const oldestReminder = Duration(days: 8);

/// How often subscribed calendars are fetched.
const syncEvery = Duration(hours: 1);

/// How far ahead the next reminder is looked for. The waiting process runs the
/// app at least daily, which looks again.
const _ahead = Duration(days: 400);

/// [e]'s reminders after [after], soonest first.
Iterable<(DateTime, Occurrence)> _alarms(CalEvent e, DateTime after) sync* {
  final minutes = e.alarm;
  if (minutes == null) return;
  final before = Duration(minutes: minutes);
  // A reminder after `after` belongs to a start after `after + before`.
  final start = after.add(before);
  for (final o in e.between(start.subtract(const Duration(days: 1)), start.add(_ahead))) {
    final at = o.start.subtract(before);
    if (at.isAfter(after)) yield (at, o);
  }
}

/// The occurrences whose reminder falls in (from, now], oldest reminder first.
/// Of one event only the latest: a daily one missed all week is told once.
List<Occurrence> dueReminders(Iterable<CalEvent> events, DateTime from, DateTime now) {
  final latest = <String, (DateTime, Occurrence)>{};
  for (final e in events) {
    for (final r in _alarms(e, from)) {
      if (r.$1.isAfter(now)) break;
      final other = latest[e.uid];
      if (other == null || r.$1.isAfter(other.$1)) latest[e.uid] = r;
    }
  }
  final due = latest.values.toList()..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final r in due) r.$2];
}

/// When the next reminder after [after] is, or null.
DateTime? nextReminder(Iterable<CalEvent> events, DateTime after) {
  DateTime? next;
  for (final e in events) {
    final first = _alarms(e, after).firstOrNull;
    if (first != null && (next == null || first.$1.isBefore(next))) next = first.$1;
  }
  return next;
}

/// The next moment Daymark must run: a reminder, or (with subscriptions) the
/// next fetch. Null when nothing is planned.
DateTime? nextMoment(Iterable<CalEvent> events, DateTime delivered, {required bool subscribed, required DateTime lastSync}) {
  final reminder = nextReminder(events, delivered);
  if (!subscribed) return reminder;
  final sync = lastSync.add(syncEvery);
  return reminder != null && reminder.isBefore(sync) ? reminder : sync;
}

/// Delivers each reminder once, across runs: [file] says where the last run
/// got to.
class ReminderLog {
  ReminderLog(this.file, {DateTime? now}) {
    final at = now ?? DateTime.now();
    var from = at;
    try {
      final ms = int.parse(RegExp(r'^upto=(\d+)$', multiLine: true).firstMatch(file.readAsStringSync())![1]!);
      final upTo = DateTime.fromMillisecondsSinceEpoch(ms);
      // Far in the future: the clock was wrong when it was written.
      if (!upTo.isAfter(at.add(const Duration(days: 1)))) {
        final oldest = at.subtract(oldestReminder);
        from = upTo.isBefore(oldest) ? oldest : upTo;
      }
    } catch (_) {
      // No state yet, or unreadable: from now.
    }
    _taken = delivered = from;
  }

  final File file;

  /// Everything up to here has been sent.
  late DateTime delivered;

  /// Everything up to here has been handed to [deliver]'s sender.
  late DateTime _taken;
  int _sending = 0;

  /// For a clock set back while running.
  final Set<String> _sent = {};

  /// Sends what fell due since the last call (the machine may have slept, or
  /// Daymark not been running). True if there was anything.
  Future<bool> deliver(Iterable<CalEvent> events, Future<void> Function(Occurrence o) send, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    final due = [
      for (final o in dueReminders(events, _taken, at))
        if (_sent.add('${o.event.uid}@${o.start.millisecondsSinceEpoch}')) o,
    ];
    _taken = at;
    _sending++;
    try {
      await Future.wait([for (final o in due) send(o)]);
    } finally {
      if (--_sending == 0) delivered = _taken;
    }
    return due.isNotEmpty;
  }

  /// Leaves the state for the waiting process. False if it couldn't be
  /// written: then there must be no waiting on it.
  bool write(DateTime? next) {
    try {
      file.parent.createSync(recursive: true);
      final tmp = File('${file.path}.tmp');
      tmp.writeAsStringSync('[wake]\nnext=${next?.millisecondsSinceEpoch ?? 0}\nupto=${delivered.millisecondsSinceEpoch}\n', flush: true);
      tmp.renameSync(file.path);
      return true;
    } catch (_) {
      return false;
    }
  }
}
