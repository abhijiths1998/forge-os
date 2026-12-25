// The clock: big and quiet (digital), or a face (analog).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../../services/shell_state.dart';
import '../gate.dart';
import '../kit.dart';
import '../store.dart';

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

final clockKind = WidgetKind(
  id: 'clock',
  name: 'Clock',
  description: 'The time and date, digital or analog',
  icon: Icons.schedule_rounded,
  group: 'Time',
  size: const Size(360, 168),
  min: const Size(180, 110),
  options: const [
    WidgetOption.choice('style', 'Style', 'digital', {'digital': 'Digital', 'analog': 'Analog'}),
    WidgetOption.choice('format', 'Hours', 'auto', {'auto': 'Like the panel', '12': '12-hour', '24': '24-hour'}),
    WidgetOption.toggle('seconds', 'Seconds', false),
    WidgetOption.toggle('details', 'Week and day of the year', true),
  ],
  build: (context, spec, place) => _Clock(spec: spec, onDesktop: place == WidgetPlace.desktop),
);

/// The desktop's own clock (Still Water): large, thin, centred, no card.
final bigClockKind = WidgetKind(
  id: 'bigclock',
  name: 'Big clock',
  description: 'The time and date, large on the wallpaper',
  icon: Icons.watch_later_outlined,
  group: 'Time',
  bare: true,
  size: const Size(760, 200),
  min: const Size(420, 200),
  options: const [
    WidgetOption.choice('format', 'Hours', 'auto', {'auto': 'Like the panel', '12': '12-hour', '24': '24-hour'}),
    WidgetOption.toggle('center', 'Centred', true),
  ],
  build: (context, spec, place) => _BigClock(spec: spec, onDesktop: place == WidgetPlace.desktop),
);

class _BigClock extends StatefulWidget {
  const _BigClock({required this.spec, required this.onDesktop});
  final WidgetSpec spec;
  final bool onDesktop;

  @override
  State<_BigClock> createState() => _BigClockState();
}

class _BigClockState extends State<_BigClock> with Ticking {
  @override
  bool get everySecond => false;

  @override
  bool get paused => DesktopGate.skip(widget.onDesktop);

  @override
  void initState() {
    super.initState();
    startTicking();
  }

  @override
  void didUpdateWidget(_BigClock old) {
    super.didUpdateWidget(old);
    startTicking();
  }

  @override
  Widget build(BuildContext context) {
    final style = StillWater.of(ShellState.instance.palette);
    final h24 = switch (widget.spec.opt('format', 'auto')) {
      '12' => false,
      '24' => true,
      _ => ShellState.instance.config?.panel.clock24H ?? false,
    };
    final hour = h24 ? now.hour.toString().padLeft(2, '0') : '${now.hour % 12 == 0 ? 12 : now.hour % 12}';
    // .big: text-shadow 0 2px 30px #1a1f4455.
    const shadow = [Shadow(color: Color(0x551A1F44), offset: Offset(0, 2), blurRadius: 25)];
    TextStyle text(double size, double weight, {double spacing = 0, double height = 1}) =>
        weighted(weight, size: size, color: style.ink, height: height, letterSpacing: spacing).copyWith(shadows: shadow, leadingDistribution: TextLeadingDistribution.even);
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.topCenter,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // The mockup's tracking trails the last digit, which sets the time
        // half of it right of centre.
        Transform.translate(
          offset: const Offset(148 * 0.045 / 2 + 0.5, 0),
          child: Text('$hour:${now.minute.toString().padLeft(2, '0')}', style: text(148, 300, spacing: -148 * 0.045)),
        ),
        const SizedBox(height: 7),
        Text('${_days[now.weekday - 1]}, ${now.day} ${months[now.month - 1]}', style: text(21, 500, height: 1.35)),
      ]),
    );
  }
}

/// ISO week number.
int isoWeek(DateTime d) {
  final thursday = d.add(Duration(days: 4 - d.weekday));
  final jan1 = DateTime(thursday.year);
  return thursday.difference(jan1).inDays ~/ 7 + 1;
}

/// Wakes on every second or minute boundary, for clocks and countdowns.
mixin Ticking<T extends StatefulWidget> on State<T> {
  Timer? _timer;
  DateTime now = DateTime.now();
  bool get everySecond;

  /// Skip repaints (a covered desktop); the next rebuild catches up.
  bool get paused => false;

  void startTicking() {
    now = DateTime.now();
    _timer?.cancel();
    final n = DateTime.now();
    final wait = everySecond ? Duration(milliseconds: 1000 - n.millisecond) : Duration(seconds: 60 - n.second, milliseconds: -n.millisecond);
    _timer = Timer(wait, () {
      if (!mounted) return;
      if (!paused) setState(() => now = DateTime.now());
      startTicking();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class _Clock extends StatefulWidget {
  const _Clock({required this.spec, required this.onDesktop});
  final WidgetSpec spec;
  final bool onDesktop;

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> with Ticking {
  @override
  bool get everySecond => widget.spec.opt('seconds', false);

  @override
  bool get paused => DesktopGate.skip(widget.onDesktop);

  @override
  void initState() {
    super.initState();
    startTicking();
  }

  @override
  void didUpdateWidget(_Clock old) {
    super.didUpdateWidget(old);
    startTicking();
  }

  bool get _h24 => switch (widget.spec.opt('format', 'auto')) {
        '12' => false,
        '24' => true,
        _ => ShellState.instance.config?.panel.clock24H ?? false,
      };

  @override
  Widget build(BuildContext context) {
    final analog = widget.spec.opt('style', 'digital') == 'analog';
    return analog ? _analog() : _digital();
  }

  String get _dateLine => '${_days[now.weekday - 1]}, ${now.day} ${months[now.month - 1]}';

  String get _details {
    final day = now.difference(DateTime(now.year)).inDays + 1;
    return 'Week ${isoWeek(now)} · day $day';
  }

  Widget _digital() {
    final p = ShellState.instance.palette;
    final h24 = _h24;
    final hour = h24 ? now.hour.toString().padLeft(2, '0') : '${now.hour % 12 == 0 ? 12 : now.hour % 12}';
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    final details = widget.spec.opt('details', true);
    return LayoutBuilder(builder: (context, c) {
      final size = math.min(c.maxHeight * (details ? 0.46 : 0.56), c.maxWidth * (everySecond ? 0.17 : 0.24)).clamp(24.0, 160.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
              Text('$hour:$mm', style: TextStyle(fontSize: size, fontWeight: FontWeight.w200, height: 1.0, letterSpacing: -size * 0.03, fontFeatures: tabular)),
              if (everySecond) Text(':$ss', style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w300, color: p.accent, fontFeatures: tabular)),
              if (!h24) Text(now.hour < 12 ? ' AM' : ' PM', style: TextStyle(fontSize: size * 0.22, fontWeight: FontWeight.w500, color: p.dimText)),
            ]),
          ),
          SizedBox(height: size * 0.12),
          Text(_dateLine, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: (size * 0.2).clamp(12.0, 22.0), fontWeight: FontWeight.w500)),
          if (details) Text(_details, maxLines: 1, style: TextStyle(fontSize: (size * 0.14).clamp(10.0, 15.0), color: p.dimText, fontFeatures: tabular)),
        ],
      );
    });
  }

  Widget _analog() {
    final p = ShellState.instance.palette;
    return LayoutBuilder(builder: (context, c) {
      final face = math.min(c.maxHeight, c.maxWidth);
      final side = c.maxWidth - face >= 120;
      final dial = SizedBox.square(dimension: face, child: CustomPaint(painter: _Face(now, p.text, p.dimText, p.accent, everySecond)));
      if (!side) return Center(child: dial);
      return Row(children: [
        dial,
        const SizedBox(width: 18),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(_days[now.weekday - 1], style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w300)),
            Text('${now.day} ${months[now.month - 1]}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
            if (widget.spec.opt('details', true)) Text(_details, style: TextStyle(fontSize: 11, color: p.dimText)),
          ]),
        ),
      ]);
    });
  }
}

class _Face extends CustomPainter {
  _Face(this.t, this.ink, this.dim, this.accent, this.seconds);
  final DateTime t;
  final Color ink, dim, accent;
  final bool seconds;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final tick = Paint()..strokeCap = StrokeCap.round;
    for (var i = 0; i < 60; i++) {
      final big = i % 5 == 0;
      if (!big && r < 50) continue;
      final a = i * math.pi / 30;
      final dir = Offset(math.sin(a), -math.cos(a));
      tick
        ..color = big ? ink.withValues(alpha: 0.7) : dim.withValues(alpha: 0.35)
        ..strokeWidth = big ? 2.2 : 1;
      canvas.drawLine(c + dir * (r - (big ? r * 0.12 : r * 0.06)), c + dir * (r - 2), tick);
    }
    void hand(double turns, double length, double width, Color color) {
      final a = turns * 2 * math.pi;
      final dir = Offset(math.sin(a), -math.cos(a));
      canvas.drawLine(c - dir * r * 0.08, c + dir * r * length, Paint()
        ..color = color
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round);
    }

    final m = t.minute + t.second / 60;
    hand(((t.hour % 12) + m / 60) / 12, 0.5, 4, ink);
    hand(m / 60, 0.74, 2.6, ink);
    if (seconds) hand(t.second / 60, 0.82, 1.2, accent);
    canvas.drawCircle(c, 3.5, Paint()..color = accent);
  }

  @override
  bool shouldRepaint(_Face old) => old.t != t || old.ink != ink || old.accent != accent;
}
