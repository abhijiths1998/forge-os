import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';
import 'package:forge_widget_kit/src/kinds/countdown.dart';
import 'package:forge_widget_kit/src/kinds/focus.dart';
import 'package:forge_widget_kit/src/kinds/upnext.dart';
import 'package:forge_widget_kit/src/kinds/world.dart';
import 'package:forge_widget_kit/src/zones.dart';

import 'fake.dart';

void main() {
  group('countdown', () {
    test('counts calendar days across midnight and clock changes', () {
      final target = DateTime(2027, 3, 29);
      expect(daysUntil(target, DateTime(2027, 3, 27, 23, 59)), 2);
      expect(daysUntil(target, DateTime(2027, 3, 28, 0, 0)), 1);
      expect(daysUntil(target, DateTime(2027, 3, 28, 23, 59)), 1);
      expect(daysUntil(target, DateTime(2027, 3, 29, 0, 0)), 0);
      expect(daysUntil(DateTime(2027, 11, 1), DateTime(2027, 10, 30, 23)), 2);
      expect(daysUntil(target, DateTime(2027, 3, 30, 1)), -1);
    });

    test('every year goes on to the next one', () {
      final born = DateTime(2000, 3, 2);
      expect(targetDay(born, DateTime(2027, 3, 2, 12), yearly: true), DateTime(2027, 3, 2));
      expect(targetDay(born, DateTime(2027, 3, 3), yearly: true), DateTime(2028, 3, 2));
      expect(targetDay(DateTime(2024, 2, 29), DateTime(2027, 1, 1), yearly: true), DateTime(2027, 3, 1));
      expect(targetDay(born, DateTime(2027, 1, 1), yearly: false), born);
    });

    test('only real days', () {
      expect(parseDay('2027-03-25'), DateTime(2027, 3, 25));
      expect(parseDay('2027-02-30'), null);
      expect(parseDay('soon'), null);
    });
  });

  group('world clock', () {
    Duration h(num hours) => Duration(minutes: (hours * 60).round());

    test('summer time starts and ends on the minute', () {
      final london = Zone.load('Europe/London')!;
      expect(london.offsetAt(DateTime.utc(2027, 3, 28, 0, 59)), h(0));
      expect(london.offsetAt(DateTime.utc(2027, 3, 28, 1)), h(1));
      expect(london.offsetAt(DateTime.utc(2027, 10, 31, 0, 59)), h(1));
      expect(london.offsetAt(DateTime.utc(2027, 10, 31, 1)), h(0));
    });

    test('the rule carries on where the table stops', () {
      final ny = Zone.load('America/New_York')!, sydney = Zone.load('Australia/Sydney')!;
      expect(ny.offsetAt(DateTime.utc(2060, 7, 1)), h(-4));
      expect(ny.offsetAt(DateTime.utc(2060, 1, 1)), h(-5));
      expect(sydney.offsetAt(DateTime.utc(2060, 1, 1)), h(11));
      expect(sydney.offsetAt(DateTime.utc(2060, 7, 1)), h(10));
      final rule = PosixRule.parse('CET-1CEST,M3.5.0,M10.5.0/3')!;
      expect(rule.offsetAt(DateTime.utc(2027, 3, 28, 0, 59)), h(1));
      expect(rule.offsetAt(DateTime.utc(2027, 3, 28, 1)), h(2));
      expect(rule.offsetAt(DateTime.utc(2027, 10, 31, 1)), h(1));
      expect(PosixRule.parse('<+0545>-5:45')!.standard, h(5.75));
    });

    test('the day over there', () {
      final tokyo = Zone.load('Asia/Tokyo')!;
      final there = tokyo.at(DateTime.utc(2027, 1, 1, 15, 0));
      expect((there.day, there.hour), (2, 0));
      expect(dayText(there, DateTime(2027, 1, 1, 20)), 'Tomorrow');
      expect(dayText(tokyo.at(DateTime.utc(2027, 1, 1, 14, 59)), DateTime(2027, 1, 1, 20)), 'Today');
      expect(offsetText(h(9), h(5.5)), '+3:30 h');
      expect(offsetText(h(-5), h(1)), '−6 h');
    });

    test('cities are found by name', () {
      expect(findZone('Tokyo'), 'Asia/Tokyo');
      expect(findZone('new york'), 'America/New_York');
      expect(findZone('Europe/London'), 'Europe/London');
      expect(findZone('Mumbai'), 'Asia/Kolkata');
      expect(findZone('Nowhere at all'), null);
    });
  });

  group('focus timer', () {
    late Directory home;
    late DateTime now;
    final ended = <FocusPhase>[];
    setUp(() {
      home = tempHome();
      now = DateTime(2027, 1, 1, 23, 50);
      ended.clear();
    });
    tearDown(() => home.deleteSync(recursive: true));

    FocusTimer open() => FocusTimer(clock: () => now)..arm((e, _) => ended.add(e));

    test('goes on through a restart and says so once', () {
      final first = open()..start(25, 5);
      now = now.add(const Duration(minutes: 10));
      first.dispose();
      final second = open();
      expect(second.state.running, true);
      expect(second.state.remaining(now), const Duration(minutes: 15));
      expect(clockText(second.state.remaining(now)), '15:00');
      second.dispose();
      // It ends while the shell is down.
      now = now.add(const Duration(minutes: 20));
      final third = open();
      expect(ended, [FocusPhase.work]);
      expect((third.state.phase, third.state.running), (FocusPhase.rest, false));
      // Past midnight: the round counts for the day it finished.
      expect(third.roundsToday, 1);
      third.dispose();
      open().dispose();
      expect(ended.length, 1);
    });

    test('one that ended long ago is not news', () {
      open()
        ..start(25, 5)
        ..dispose();
      now = now.add(const Duration(hours: 9));
      final later = open();
      expect(ended, isEmpty);
      expect(later.state.phase, FocusPhase.rest);
      later.dispose();
    });

    test('a running timer only tells when something changed', () {
      final t = open()..start(25, 5);
      var told = 0;
      t.addListener(() => told++);
      now = now.add(const Duration(minutes: 1));
      t.check();
      expect(told, 0);
      now = now.add(const Duration(minutes: 30));
      t.check();
      expect(told, 1);
      t.dispose();
    });

    test('pause, resume, skip', () {
      final t = open()..start(25, 5);
      now = now.add(const Duration(minutes: 5));
      t.pause();
      now = now.add(const Duration(hours: 1));
      expect(t.state.remaining(now), const Duration(minutes: 20));
      t.start(50, 10);
      expect(t.state.remaining(now), const Duration(minutes: 20));
      t.skip();
      expect((t.state.phase, t.state.running, t.state.started), (FocusPhase.rest, false, false));
      // A new phase takes the lengths of the widget that starts it.
      t.start(50, 10);
      expect(t.state.remaining(now), const Duration(minutes: 10));
      t.dispose();
    });
  });

  group('up next', () {
    late Directory home, dir;
    setUp(() {
      home = tempHome();
      dir = Directory('${home.path}/data/forgeos/calendar')..createSync(recursive: true);
    });
    tearDown(() => home.deleteSync(recursive: true));

    String event(String uid, String title, String start, {String? end, String extra = ''}) =>
        'BEGIN:VEVENT\r\nUID:$uid\r\nSUMMARY:$title\r\nDTSTART$start\r\n${end == null ? '' : 'DTEND$end\r\n'}${extra}END:VEVENT\r\n';
    void calendar(String id, String events) => File('${dir.path}/$id.ics').writeAsStringSync('BEGIN:VCALENDAR\r\nVERSION:2.0\r\n${events}END:VCALENDAR\r\n');

    test('repeats, exceptions, whole days and hidden calendars', () {
      File('${dir.path}/calendars.json').writeAsStringSync('[{"id":"a","name":"A","colour":1},{"id":"b","name":"B","colour":2,"visible":false}]');
      calendar(
          'a',
          event('stand', 'Stand-up', ':20270104T093000', end: ':20270104T094500', extra: 'RRULE:FREQ=WEEKLY;BYDAY=MO,WE\r\nEXDATE:20270106T093000\r\n') +
              event('trip', 'Away', ';VALUE=DATE:20270111', end: ';VALUE=DATE:20270113') +
              event('past', 'Over', ':20270101T100000', end: ':20270101T110000'));
      calendar('b', event('x', 'Hidden', ':20270105T100000'));
      final before = File('${dir.path}/a.ics').readAsStringSync();
      final agenda = Agenda(dir);
      final next = agenda.upcoming(DateTime(2027, 1, 4, 9, 40), days: 10);
      expect([for (final o in next) '${o.event.title} ${o.start.day}'], ['Stand-up 4', 'Away 11', 'Stand-up 11', 'Stand-up 13']);
      expect(relativeDay(next.first.start, DateTime(2027, 1, 3, 23, 59)), 'Tomorrow');
      expect(File('${dir.path}/a.ics').readAsStringSync(), before);
      agenda.dispose();
    });

    test('no calendar at all', () {
      final agenda = Agenda(Directory('${home.path}/none'));
      expect(agenda.upcoming(DateTime(2027)), isEmpty);
      expect(Directory('${home.path}/none').existsSync(), false);
      agenda.dispose();
    });
  });
}
