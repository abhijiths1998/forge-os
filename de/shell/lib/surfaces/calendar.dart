// The calendar under the Still Water middle pill: the month in the middle of
// the screen, with today marked. Notifications stay on Super+N, in quick
// settings' More view, and on a button here.

import 'package:flutter/material.dart';
import 'package:forge_calendar/dates.dart' show firstWeekday, monthNames, shortDay;
import 'package:forge_ui/forge_ui.dart';

import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';

class CalendarPopup extends StatefulWidget {
  const CalendarPopup({super.key});

  @override
  State<CalendarPopup> createState() => _CalendarPopupState();
}

class _CalendarPopupState extends State<CalendarPopup> {
  final DateTime _today = DateTime.now();
  late DateTime _month = DateTime(_today.year, _today.month);

  void _move(int months) {
    setState(() => _month = DateTime(_month.year, _month.month + months));
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final style = StillWater.of(p);
    final unread = s.system?.notifications.length ?? 0;
    // Weeks start as in Forge Calendar: on the locale's first day.
    final leading = (_month.weekday - firstWeekday + 7) % 7;
    return GlassPanel(
      id: PaneId.calendar,
      palette: p,
      width: 336,
      padding: const EdgeInsets.all(16),
      radius: 26,
      origin: Alignment.topCenter,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Press(
            key: const ValueKey('prev-month'),
            onTap: () => _move(-1),
            radius: 12,
            width: 30,
            height: 30,
            child: Center(child: LineIcon('chevron-left', size: 16, color: style.ink)),
          ),
          Expanded(child: Text('${monthNames[_month.month - 1]} ${_month.year}', textAlign: TextAlign.center, style: style.strong.copyWith(fontSize: 15.5))),
          Press(
            key: const ValueKey('next-month'),
            onTap: () => _move(1),
            radius: 12,
            width: 30,
            height: 30,
            child: Center(child: LineIcon('chevron-right', size: 16, color: style.ink)),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [for (var i = 0; i < 7; i++) Expanded(child: Center(child: Text(shortDay((firstWeekday - 1 + i) % 7 + 1), style: style.small)))]),
        const SizedBox(height: 6),
        // Six rows always, so the pane doesn't change size while moving months.
        for (var week = 0; week < 6; week++)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(children: [
              for (var col = 0; col < 7; col++) ...[
                if (col > 0) const SizedBox(width: 4),
                Expanded(child: _day(week * 7 + col - leading + 1, style)),
              ],
            ]),
          ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: Press(
              key: const ValueKey('calendar-notifications'),
              onTap: () => s.toggle(Popup.notifications),
              fill: style.fill,
              radius: 12,
              height: 34,
              child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [
                LineIcon('bell', size: 14, color: style.ink),
                const SizedBox(width: 7),
                Text('Notifications', style: style.small.copyWith(color: style.ink)),
                if (unread > 0) ...[
                  const SizedBox(width: 5),
                  Container(width: 5, height: 5, decoration: BoxDecoration(color: style.accent, shape: BoxShape.circle)),
                ],
              ]))),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Press(
              key: const ValueKey('open-calendar'),
              onTap: () => s.run('forge-calendar'),
              fill: style.fill,
              radius: 12,
              height: 34,
              child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: Text('Open calendar', style: style.small.copyWith(color: style.ink)))),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _day(int day, StillWater style) {
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    if (day < 1 || day > daysInMonth) return const SizedBox(height: 36);
    final date = DateTime(_month.year, _month.month, day);
    final today = date.year == _today.year && date.month == _today.month && date.day == _today.day;
    return Container(
      height: 36,
      alignment: Alignment.center,
      decoration: today ? BoxDecoration(color: style.accent, borderRadius: BorderRadius.circular(12)) : null,
      child: Text(
        '$day',
        style: (today ? style.strong : style.body).copyWith(color: today ? style.onAccent : style.ink, fontFeatures: tabularFigures),
      ),
    );
  }
}
