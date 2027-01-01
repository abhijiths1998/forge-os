import 'dart:io';

import 'package:daymark/ics.dart';
import 'package:daymark/wake.dart';
import 'package:test/test.dart';

CalEvent event(String uid, DateTime start, {int? alarm = 10, bool allDay = false, Recurrence? repeat, Set<DateTime>? exdates}) => CalEvent(
    uid: uid, calendar: 'p', title: uid, start: start, end: allDay ? DateTime(start.year, start.month, start.day + 1) : start.add(const Duration(hours: 1)),
    alarm: alarm, allDay: allDay, repeat: repeat, exdates: exdates);

void main() {
  final now = DateTime(2027, 1, 10, 12);

  group('the next moment', () {
    DateTime? next(List<CalEvent> e, {bool subscribed = false, DateTime? lastSync}) =>
        nextMoment(e, now, subscribed: subscribed, lastSync: lastSync ?? now);

    test('nothing planned', () {
      expect(next([]), isNull);
      expect(next([event('no alarm', DateTime(2027, 1, 11), alarm: null)]), isNull);
      expect(next([event('past', DateTime(2027, 1, 9))]), isNull);
    });
    test('the soonest reminder, not the soonest event', () {
      expect(next([event('a', DateTime(2027, 1, 10, 14)), event('b', DateTime(2027, 1, 11, 9), alarm: 1440)]), DateTime(2027, 1, 10, 12, 0).add(const Duration(hours: 1, minutes: 50)));
      expect(next([event('b', DateTime(2027, 1, 11, 9), alarm: 1440)]), isNull, reason: 'its reminder was at 9 today');
    });
    test('recurring: the next one, with exceptions, however old', () {
      final daily = event('d', DateTime(2020, 3, 1, 9), repeat: const Recurrence(Freq.daily), exdates: {DateTime(2027, 1, 11, 9)});
      expect(next([daily]), DateTime(2027, 1, 12, 8, 50));
      final weekly = event('w', DateTime(2026, 1, 5, 13), repeat: const Recurrence(Freq.weekly, byDay: [1, 5]));
      expect(next([weekly]), DateTime(2027, 1, 11, 12, 50));
      expect(next([event('y', DateTime(2000, 1, 1, 9), repeat: const Recurrence(Freq.yearly))]), DateTime(2028, 1, 1, 8, 50));
      expect(next([event('over', DateTime(2020, 1, 1), repeat: const Recurrence(Freq.daily, count: 3))]), isNull);
    });
    test('a reminder weeks before its event', () {
      expect(next([event('a', DateTime(2027, 2, 1, 12), alarm: 14 * 1440)]), DateTime(2027, 1, 18, 12));
    });
    test('all-day: from its midnight', () {
      expect(next([event('a', DateTime(2027, 1, 12), allDay: true, alarm: 15 * 60)]), DateTime(2027, 1, 11, 9));
    });
    test('subscriptions: the hourly fetch, unless a reminder is sooner', () {
      final last = DateTime(2027, 1, 10, 11, 45);
      expect(next([], subscribed: true, lastSync: last), DateTime(2027, 1, 10, 12, 45));
      expect(next([event('a', DateTime(2027, 1, 10, 12, 30))], subscribed: true, lastSync: last), DateTime(2027, 1, 10, 12, 20));
      expect(next([event('a', DateTime(2027, 1, 10, 18))], subscribed: true, lastSync: last), DateTime(2027, 1, 10, 12, 45));
    });
  });

  group('delivered once', () {
    late Directory dir;
    late File file;
    final sent = <String>[];
    Future<void> send(Occurrence o) async => sent.add('${o.event.uid} ${o.start.day}');
    final events = [event('a', DateTime(2027, 1, 10, 12, 10))]; // reminder at 12:00

    setUp(() {
      dir = Directory.systemTemp.createTempSync('wake');
      file = File('${dir.path}/daymark/wake');
      sent.clear();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    /// A run of the app: starts, delivers, writes the state, ends.
    Future<void> run(DateTime at, [List<CalEvent>? all]) async {
      final log = ReminderLog(file, now: at);
      await log.deliver(all ?? events, send, now: at);
      log.write(nextReminder(all ?? events, log.delivered));
    }

    test('fallen due while the app was starting or the computer slept', () async {
      await run(DateTime(2027, 1, 10, 11)); // writes "up to 11:00"
      expect(sent, isEmpty);
      expect(file.readAsStringSync(), contains('next=${DateTime(2027, 1, 10, 12).millisecondsSinceEpoch}\n'));
      await run(DateTime(2027, 1, 10, 12, 0, 3));
      await run(DateTime(2027, 1, 10, 12, 0, 3));
      await run(DateTime(2027, 1, 11));
      expect(sent, ['a 10']);
    });
    test('without a state, only from now on', () async {
      await run(DateTime(2027, 1, 10, 13));
      expect(sent, isEmpty);
      file.writeAsStringSync('nonsense');
      await run(DateTime(2027, 1, 10, 13));
      expect(sent, isEmpty);
    });
    test('very old ones are left, eight days are not', () async {
      await run(DateTime(2026, 12, 1), []);
      await run(DateTime(2027, 1, 10, 12), [event('nine days', DateTime(2027, 1, 1, 9)), event('seven', DateTime(2027, 1, 3, 9))]);
      expect(sent, ['seven 3']);
    });
    test('a daily event missed five days is told once, the latest', () async {
      final daily = [event('d', DateTime(2026, 1, 1, 9), repeat: const Recurrence(Freq.daily))];
      await run(DateTime(2027, 1, 5, 12), daily);
      sent.clear();
      await run(DateTime(2027, 1, 10, 12), daily);
      expect(sent, ['d 10']);
      await run(DateTime(2027, 1, 10, 12, 1), daily);
      expect(sent, ['d 10']);
      await run(DateTime(2027, 1, 11, 12), daily);
      expect(sent, ['d 10', 'd 11']);
    });
    test('two events missed are two notifications, and none twice', () async {
      final two = [
        event('d', DateTime(2026, 1, 1, 9), repeat: const Recurrence(Freq.daily)),
        event('w', DateTime(2026, 1, 5, 13), repeat: const Recurrence(Freq.weekly, byDay: [1, 5])),
      ];
      await run(DateTime(2027, 1, 5, 14), two);
      sent.clear();
      await run(DateTime(2027, 1, 10, 12), two);
      expect(sent, ['w 8', 'd 10']);
      await run(DateTime(2027, 1, 10, 12, 1), two);
      expect(sent, ['w 8', 'd 10']);
    });
    test('a state that can\'t be written says so', () {
      // The app then stays loaded instead of leaving the waiting process a stale one.
      Directory('${file.path}/in the way').createSync(recursive: true);
      expect(ReminderLog(file, now: now).write(null), isFalse);
    });
    test('not counted as delivered until sent', () async {
      await run(DateTime(2027, 1, 10, 11));
      final log = ReminderLog(file, now: DateTime(2027, 1, 10, 12, 1));
      var release = false;
      final done = log.deliver(events, (o) async {
        while (!release) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }, now: DateTime(2027, 1, 10, 12, 1));
      expect(log.delivered, DateTime(2027, 1, 10, 11));
      // A save meanwhile writes the old time, and the reminder as still due.
      log.write(nextReminder(events, log.delivered));
      expect(file.readAsStringSync(), contains('upto=${DateTime(2027, 1, 10, 11).millisecondsSinceEpoch}\n'));
      release = true;
      expect(await done, isTrue);
      expect(log.delivered, DateTime(2027, 1, 10, 12, 1));
    });
    test('a clock set back while running does not repeat', () async {
      await run(DateTime(2027, 1, 10, 11));
      final log = ReminderLog(file, now: DateTime(2027, 1, 10, 12, 1));
      await log.deliver(events, send, now: DateTime(2027, 1, 10, 12, 1));
      await log.deliver(events, send, now: DateTime(2027, 1, 10, 11, 30));
      await log.deliver(events, send, now: DateTime(2027, 1, 10, 12, 2));
      expect(sent, ['a 10']);
    });
  });
}
