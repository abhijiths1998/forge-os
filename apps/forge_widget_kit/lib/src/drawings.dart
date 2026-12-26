// Small shared drawings: sparklines, rings, and how numbers are written.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'data.dart';

/// Numbers that don't jiggle as they change.
const tabular = [FontFeature.tabularFigures()];

/// A filled line graph of 0..`max` values, newest on the right.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.values, required this.color, this.max = 100, this.capacity = 120});
  final List<double> values;
  final Color color;
  final double max;

  /// Samples across the full width (fewer sit on the right).
  final int capacity;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _SparkPainter(List.of(values), color, max, capacity), size: Size.infinite);
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.values, this.color, this.max, this.capacity);
  final List<double> values;
  final Color color;
  final double max;
  final int capacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.isEmpty) return;
    final dx = size.width / (capacity - 1);
    final x0 = size.width - dx * (values.length - 1);
    Offset at(int i) => Offset(x0 + dx * i, size.height - (values[i] / max).clamp(0.0, 1.0) * (size.height - 2) - 1);
    final line = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < values.length; i++) {
      // Smoothed through the midpoints.
      final a = at(i - 1), b = at(i);
      final m = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
      line.quadraticBezierTo(a.dx, a.dy, m.dx, m.dy);
    }
    line.lineTo(at(values.length - 1).dx, at(values.length - 1).dy);
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(x0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [color.withValues(alpha: 0.35), color.withValues(alpha: 0.0)])
            .createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) => true;
}

/// A ring gauge (0..1) with a label in the middle.
class Ring extends StatelessWidget {
  const Ring({super.key, required this.value, required this.color, required this.child, this.size = 64, this.stroke = 6});
  final double value;
  final Color color;
  final Widget child;
  final double size;
  final double stroke;

  @override
  Widget build(BuildContext context) {
    final track = WidgetData.instance.palette.text.withValues(alpha: 0.12);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _RingPainter(value.clamp(0.0, 1.0), color, track, stroke), child: Center(child: child)),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value, this.color, this.track, this.stroke);
  final double value;
  final Color color, track;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(r, 0, math.pi * 2, false, paint..color = track);
    if (value > 0) canvas.drawArc(r, -math.pi / 2, math.pi * 2 * value, false, paint..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value || old.color != color || old.track != track;
}

/// Hotter is redder: the accent up to `warm`, then towards neutral and
/// negative (temperatures, usage).
Color heat(ForgePalette p, double v, {double warm = 70, double hot = 90}) {
  if (v < warm) return p.accent;
  if (v < hot) return Color.lerp(p.accent, p.colours.base.neutral, (v - warm) / (hot - warm))!;
  return p.negative;
}

/// 1536 → "1.5 GB"; 512 → "512 MB".
String mb(num v) => v >= 1024 ? '${(v / 1024).toStringAsFixed(1)} GB' : '${v.round()} MB';

/// 93784 s → "1d 2h"; 3720 → "1h 2m".
String duration(int secs) {
  final d = secs ~/ 86400, h = secs % 86400 ~/ 3600, m = secs % 3600 ~/ 60;
  if (d > 0) return '${d}d ${h}h';
  if (h > 0) return '${h}h ${m}m';
  return '${m}m';
}
