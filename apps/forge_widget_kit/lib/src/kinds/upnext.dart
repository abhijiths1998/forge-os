// Today's and the next events from Forge Calendar.

import 'package:flutter/material.dart';
import 'package:forge_calendar/ics.dart';
import 'package:forge_ui/forge_ui.dart';

import '../agenda.dart';
import '../kit.dart';
import '../parts.dart';
import '../ticking.dart';

const calendarApp = 'org.forgeos.calendar';

final upNextKind = WidgetKind(
  id: 'upnext',
  name: 'Up next',
  description: 'What is coming in Forge Calendar',
  icon: Icons.event_rounded,
  group: 'Productivity',
  small: const Size(240, 150),
  size: const Size(340, 260),
  large: const Size(400, 420),
  min: const Size(200, 120),
  onTap: (_) => WidgetData.instance.openApp(calendarApp),
  build: (context, spec, place) => _UpNext(agenda: Agenda.instance, place: place),
);

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Today", "Tomorrow", "Thu 25 Mar".
String relativeDay(DateTime t, DateTime now) {
  final d = DateTime.utc(t.year, t.month, t.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  return d <= 0 ? 'Today' : (d == 1 ? 'Tomorrow' : '${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}');
}

class _UpNext extends StatefulWidget {
  const _UpNext({required this.agenda, required this.place});
  final Agenda agenda;
  final WidgetPlace place;

  @override
  State<_UpNext> createState() => _UpNextState();
}

class _UpNextState extends State<_UpNext> with Ticking {
  @override
  bool get everySecond => false;

  @override
  bool get paused => WidgetData.instance.covered(widget.place);

  @override
  void initState() {
    super.initState();
    widget.agenda.addListener(_changed);
    startTicking();
  }

  @override
  void didUpdateWidget(_UpNext old) {
    super.didUpdateWidget(old);
    startTicking();
  }

  @override
  void dispose() {
    widget.agenda.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!paused) setState(() {});
  }

  String _clock(DateTime t) {
    final mm = '${t.minute}'.padLeft(2, '0');
    if (WidgetData.instance.clock24H) return '${'${t.hour}'.padLeft(2, '0')}:$mm';
    return '${t.hour % 12 == 0 ? 12 : t.hour % 12}:$mm ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  String _when(Occurrence o) {
    if (o.allDay) return 'All day';
    if (!o.start.isAfter(now)) return 'Now, until ${_clock(o.end)}';
    return '${_clock(o.start)} – ${_clock(o.end)}';
  }

  @override
  Widget build(BuildContext context) {
    final s = still;
    final next = widget.agenda.upcoming(now);
    return LayoutBuilder(builder: (context, c) {
      const header = StillHeader(icon: Icons.event_rounded, title: 'Up next');
      if (next.isEmpty) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (c.maxHeight >= 180) header,
          Expanded(
            child: EmptyState(icon: Icons.event_available_rounded, title: 'Nothing coming up', message: 'Your calendar is clear.', action: 'Open Calendar', onAction: () => WidgetData.instance.openApp(calendarApp)),
          ),
        ]);
      }
      // Small: just the next one.
      if (c.maxHeight < 160) {
        final o = next.first;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          header,
          const Spacer(),
          Text(o.event.title, maxLines: c.maxHeight >= 112 ? 2 : 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 15.5, color: s.ink, height: 1.25)),
          const SizedBox(height: 2),
          Text('${relativeDay(o.start, now)} · ${_when(o)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: s.quiet),
        ]);
      }
      final places = c.maxHeight >= 320;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        const SizedBox(height: 4),
        Expanded(
          child: LayoutBuilder(builder: (context, b) {
            // Days and events, as many as fit whole.
            final rows = <Widget>[];
            var room = b.maxHeight;
            String? day;
            for (final (i, o) in next.indexed) {
              final label = relativeDay(o.start, now);
              final where = places && o.event.location.isNotEmpty;
              final need = (label == day ? 0 : 24) + (where ? 58 : 44);
              if (need > room) break;
              room -= need;
              if (label != day) {
                day = label;
                rows.add(SizedBox(height: 24, child: Align(alignment: const Alignment(-1, 0.5), child: Text(label, style: weighted(650, size: 12.5, color: s.ink)))));
              }
              rows.add(_row(o, first: i == 0, where: where));
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
          }),
        ),
      ]);
    });
  }

  Widget _row(Occurrence o, {required bool first, required bool where}) {
    final s = still;
    return Container(
      height: where ? 54 : 40,
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      // The one that's next stands on a fill.
      decoration: BoxDecoration(color: first ? s.fill : Colors.transparent, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Container(width: 3, height: where ? 34 : 24, decoration: BoxDecoration(color: first ? s.accent : s.dim.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(o.event.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 13.5, color: s.ink, height: 1.25)),
            Text(_when(o), maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 11.5, color: s.ink, height: 1.3).copyWith(fontFeatures: tabularFigures)),
            if (where) Text(o.event.location, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 11.5, color: s.ink, height: 1.3)),
          ]),
        ),
      ]),
    );
  }
}
