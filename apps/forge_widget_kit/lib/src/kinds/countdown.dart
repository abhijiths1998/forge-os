// Days to a date, with a name.

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../kit.dart';
import '../parts.dart';
import '../store.dart';
import '../ticking.dart';

final countdownKind = WidgetKind(
  id: 'countdown',
  name: 'Countdown',
  description: 'Days until a date that matters',
  icon: Icons.hourglass_bottom_rounded,
  group: 'Time',
  small: const Size(200, 150),
  size: const Size(320, 150),
  large: const Size(320, 260),
  min: const Size(170, 120),
  options: const [
    WidgetOption.text('name', 'Name', '', help: 'What you are waiting for'),
    WidgetOption.date('date', 'Date'),
    WidgetOption.toggle('yearly', 'Every year', false, help: 'Birthdays and the like: on to the next one'),
  ],
  build: (context, spec, place) => _Countdown(spec: spec, place: place),
);

/// "2027-03-25" as a day; null if it isn't one.
DateTime? parseDay(String s) {
  final m = RegExp(r'^(\d{4})-(\d\d)-(\d\d)$').firstMatch(s.trim());
  if (m == null) return null;
  final d = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  return d.month == int.parse(m[2]!) && d.day == int.parse(m[3]!) ? d : null;
}

String dayKey(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

/// Whole days on the calendar, whatever the clocks do in between.
int daysUntil(DateTime target, DateTime now) =>
    DateTime.utc(target.year, target.month, target.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;

/// The day counted to: with [yearly], its next anniversary (29 February is
/// 1 March in other years).
DateTime targetDay(DateTime date, DateTime now, {required bool yearly}) {
  if (!yearly || daysUntil(date, now) >= 0) return date;
  final this_ = DateTime(now.year, date.month, date.day);
  return daysUntil(this_, now) >= 0 ? this_ : DateTime(now.year + 1, date.month, date.day);
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

class _Countdown extends StatefulWidget {
  const _Countdown({required this.spec, required this.place});
  final WidgetSpec spec;
  final WidgetPlace place;

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> with Ticking {
  @override
  bool get everySecond => false;

  @override
  bool get paused => WidgetData.instance.covered(widget.place);

  @override
  void initState() {
    super.initState();
    startTicking();
  }

  @override
  void didUpdateWidget(_Countdown old) {
    super.didUpdateWidget(old);
    startTicking();
  }

  @override
  Widget build(BuildContext context) {
    final s = still;
    final date = parseDay(widget.spec.opt('date', ''));
    if (date == null) {
      return EmptyState(icon: Icons.hourglass_bottom_rounded, title: 'Count down to a day', message: 'A trip, a deadline, a birthday.', action: 'Pick a date', onAction: () => WidgetData.instance.openOptions(widget.spec));
    }
    final target = targetDay(date, now, yearly: widget.spec.opt('yearly', false));
    final days = daysUntil(target, now);
    final name = widget.spec.opt('name', '').trim();
    final title = name.isEmpty ? 'Countdown' : name;
    final when = '${_weekdays[target.weekday - 1]} ${target.day} ${_months[target.month - 1]}${target.year == now.year ? '' : ' ${target.year}'}';
    final number = days == 0 ? 'Today' : '${days.abs()}';
    final unit = days == 0 ? '' : '${days.abs() == 1 ? 'day' : 'days'} ${days > 0 ? 'to go' : 'ago'}';
    Widget big(double size, Alignment at) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: at,
          child: Text(number, style: weighted(300, size: size, color: days == 0 ? s.accent : s.ink, height: 1.05, letterSpacing: -size * 0.03)),
        );
    final heading = Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: weighted(650, size: 15.5, color: s.ink, height: 1.25));

    return LayoutBuilder(builder: (context, c) {
      if (c.maxHeight >= 180) {
        final weeks = days.abs() ~/ 7, rest = days.abs() % 7;
        return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          heading,
          Flexible(child: big(96, Alignment.center)),
          if (unit.isNotEmpty) Text(unit, style: weighted(500, size: 14, color: s.ink)),
          const SizedBox(height: 10),
          Text(when, style: s.quiet),
          if (weeks > 0) Text('$weeks ${weeks == 1 ? 'week' : 'weeks'}${rest == 0 ? '' : ' and $rest ${rest == 1 ? 'day' : 'days'}'}', style: s.quiet),
        ]);
      }
      if (c.maxWidth >= 240) {
        return Row(children: [
          ConstrainedBox(constraints: BoxConstraints(maxWidth: c.maxWidth * 0.48), child: big(68, Alignment.centerLeft)),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
              heading,
              const SizedBox(height: 2),
              if (unit.isNotEmpty) Text(unit, style: s.quiet.copyWith(color: s.ink)),
              Text(when, maxLines: 2, overflow: TextOverflow.ellipsis, style: s.quiet),
            ]),
          ),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 14, color: s.ink)),
        Flexible(child: big(52, Alignment.centerLeft)),
        Text(unit.isEmpty ? when : unit, maxLines: 1, overflow: TextOverflow.ellipsis, style: s.quiet),
      ]);
    });
  }
}
