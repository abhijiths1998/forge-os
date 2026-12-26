// The time in up to four cities.

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../kit.dart';
import '../parts.dart';
import '../store.dart';
import '../ticking.dart';
import '../zones.dart';

final worldKind = WidgetKind(
  id: 'worldclock',
  name: 'World clock',
  description: 'The time in up to four cities',
  icon: Icons.public_rounded,
  group: 'Time',
  small: const Size(220, 150),
  size: const Size(320, 230),
  large: const Size(380, 300),
  min: const Size(200, 120),
  options: const [
    WidgetOption.text('city1', 'First city', '', help: 'For example Tokyo, London or New York'),
    WidgetOption.text('city2', 'Second city', ''),
    WidgetOption.text('city3', 'Third city', ''),
    WidgetOption.text('city4', 'Fourth city', ''),
    WidgetOption.choice('format', 'Hours', 'auto', {'auto': 'Like the panel', '12': '12-hour', '24': '24-hour'}),
  ],
  build: (context, spec, place) => _World(spec: spec, place: place),
);

/// How far [there]'s wall clock is from [now]'s: "+3:30 h", "same time".
String offsetText(Duration there, Duration here) {
  final m = (there - here).inMinutes;
  if (m == 0) return 'Same time';
  final a = m.abs();
  return '${m < 0 ? '−' : '+'}${a ~/ 60}${a % 60 == 0 ? '' : ':${'${a % 60}'.padLeft(2, '0')}'} h';
}

/// Which day it is there, seen from here.
String dayText(DateTime there, DateTime now) {
  final d = DateTime.utc(there.year, there.month, there.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  return d == 0 ? 'Today' : (d > 0 ? 'Tomorrow' : 'Yesterday');
}

class _City {
  _City(this.query, this.zone);
  final String query;
  final Zone? zone;

  String get name {
    final q = query.trim();
    return q.isEmpty || q.contains('/') ? (zone?.name ?? q).split('/').last.replaceAll('_', ' ') : q[0].toUpperCase() + q.substring(1);
  }
}

class _World extends StatefulWidget {
  const _World({required this.spec, required this.place});
  final WidgetSpec spec;
  final WidgetPlace place;

  @override
  State<_World> createState() => _WorldState();
}

class _WorldState extends State<_World> with Ticking {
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
  void didUpdateWidget(_World old) {
    super.didUpdateWidget(old);
    startTicking();
  }

  List<_City> get _cities => [
        for (var i = 1; i <= 4; i++)
          if (widget.spec.opt('city$i', '').trim() case final q when q.isNotEmpty) _City(q, switch (findZone(q)) { final z? => Zone.load(z), null => null }),
      ];

  bool get _h24 => switch (widget.spec.opt('format', 'auto')) { '12' => false, '24' => true, _ => WidgetData.instance.clock24H };

  String _time(DateTime t) {
    final mm = '${t.minute}'.padLeft(2, '0');
    if (_h24) return '${'${t.hour}'.padLeft(2, '0')}:$mm';
    return '${t.hour % 12 == 0 ? 12 : t.hour % 12}:$mm ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  @override
  Widget build(BuildContext context) {
    final cities = _cities;
    return LayoutBuilder(builder: (context, c) {
      final header = const StillHeader(icon: Icons.public_rounded, title: 'World clock');
      if (cities.isEmpty) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (c.maxHeight >= 180) header,
          Expanded(
            child: EmptyState(icon: Icons.public_rounded, title: 'No cities yet', message: 'See the time where your people are.', action: 'Choose a city', onAction: () => WidgetData.instance.openOptions(widget.spec)),
          ),
        ]);
      }
      // One city and little room: it gets the whole card.
      if (cities.length == 1 || c.maxHeight < 110) return _single(cities.first);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        const SizedBox(height: 6),
        Expanded(
          child: LayoutBuilder(builder: (context, b) {
            // As many as fit, none cut off.
            final fit = (b.maxHeight / 36).floor().clamp(1, cities.length);
            return Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [for (final city in cities.take(fit)) _row(city, narrow: b.maxWidth < 240)]);
          }),
        ),
      ]);
    });
  }

  Widget _single(_City city) {
    final s = still;
    final z = city.zone;
    final there = z?.at(now);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
      Text(city.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 14, color: s.ink)),
      Flexible(
        child: FittedBox(
          alignment: Alignment.centerLeft,
          child: Text(there == null ? '––:––' : _time(there), style: weighted(300, size: 46, color: s.ink, height: 1.15).copyWith(fontFeatures: tabularFigures)),
        ),
      ),
      Text(there == null ? 'City not found' : '${dayText(there, now)} · ${offsetText(z!.offsetAt(now), now.timeZoneOffset)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: s.small),
    ]);
  }

  Widget _row(_City city, {required bool narrow}) {
    final s = still;
    final z = city.zone;
    final there = z?.at(now);
    final day = there == null ? '' : dayText(there, now);
    final off = there == null ? '' : offsetText(z!.offsetAt(now), now.timeZoneOffset);
    // Little room: the day only when it isn't today.
    final under = there == null ? 'City not found' : (narrow ? (day == 'Today' ? off : day) : '$day · $off');
    final night = there != null && (there.hour < 6 || there.hour >= 19);
    return SizedBox(
      height: 36,
      child: Row(children: [
        Icon(there == null ? Icons.help_outline_rounded : (night ? Icons.dark_mode_outlined : Icons.light_mode_outlined), size: 16, color: s.dim),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(city.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 14, color: s.ink, height: 1.2)),
            Text(under, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 11.5, color: s.dim, height: 1.25)),
          ]),
        ),
        const SizedBox(width: 8),
        if (there != null) Text(_time(there), style: weighted(300, size: 22, color: s.ink).copyWith(fontFeatures: tabularFigures)),
      ]),
    );
  }
}
