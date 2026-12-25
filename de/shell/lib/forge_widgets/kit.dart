// The pieces every Forge widget is made of: its kind (name, sizes, options,
// how to build it), the glass card it sits in, and small shared drawings
// (sparklines, rings, headers).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/shell_state.dart';
import 'store.dart';

/// Must match WIDGET_RADIUS in forge-comp's render.rs (the glass behind).
const widgetRadius = 22.0;

/// Where a widget is drawn: on the desktop or in the board's column.
enum WidgetPlace { desktop, board }

enum OptionType { toggle, choice, text, longText, number }

/// One setting of a widget kind, edited in the options sheet.
class WidgetOption {
  const WidgetOption.toggle(this.key, this.label, bool this.fallback, {this.help})
      : type = OptionType.toggle,
        choices = const {},
        min = 0,
        max = 0;
  const WidgetOption.choice(this.key, this.label, String this.fallback, this.choices, {this.help})
      : type = OptionType.choice,
        min = 0,
        max = 0;
  const WidgetOption.text(this.key, this.label, String this.fallback, {this.help, bool long = false})
      : type = long ? OptionType.longText : OptionType.text,
        choices = const {},
        min = 0,
        max = 0;
  const WidgetOption.number(this.key, this.label, num this.fallback, {required this.min, required this.max, this.help})
      : type = OptionType.number,
        choices = const {};

  final String key;
  final String label;
  final String? help;
  final OptionType type;
  final Object fallback;
  final Map<String, String> choices;
  final num min, max;
}

typedef WidgetBuilderFn = Widget Function(BuildContext context, WidgetSpec spec, WidgetPlace place);

class WidgetKind {
  const WidgetKind({
    required this.id,
    required this.name,
    required this.description,
    required this.icon,
    required this.group,
    required this.size,
    required this.min,
    required this.build,
    this.options = const [],
    this.onTap,
    this.bare = false,
  });

  /// Drawn straight on the wallpaper: no card, no glass.
  final bool bare;

  final String id;
  final String name;
  final String description;
  final IconData icon;

  /// The gallery's section: Time, System, Media, Productivity…
  final String group;

  /// Default and smallest size on the desktop (logical px).
  final Size size;
  final Size min;
  final WidgetBuilderFn build;
  final List<WidgetOption> options;

  /// A tap on the card outside its own buttons (e.g. open Forge Thermal).
  final void Function(WidgetSpec spec)? onTap;
}

/// Every widget kind, by id. Filled by registerWidgets() (kinds/all.dart).
final widgetKinds = <String, WidgetKind>{};

/// The gallery's sections, in order.
const widgetGroups = ['Time', 'System', 'Media', 'Productivity', 'Gaming', 'Custom'];

/// The card a widget sits in. On the desktop it is forge-comp's glass, so it
/// paints no fill or rim there; the board and edit mode draw their own.
class WidgetCard extends StatelessWidget {
  const WidgetCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.opaque = false, this.solid = false, this.highlight = false});
  final Widget child;
  final EdgeInsets padding;

  /// No glass behind it (the board, the gallery's previews): a denser fill.
  final bool opaque;

  /// Edit mode: no glass behind any card (its input region covers the
  /// whole layer, so forge-comp can't tell the cards apart); near opaque.
  final bool solid;

  /// Edit mode's selected card.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    final own = solid || opaque;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: own ? p.window.withValues(alpha: solid ? 0.97 : 0.72) : null,
        borderRadius: BorderRadius.circular(widgetRadius),
        // Clear on the glass, not absent: the border also insets the content.
        border: Border.all(color: highlight ? p.accent : (own ? p.rim : Colors.transparent), width: highlight ? 1.5 : 1),
      ),
      child: DefaultTextStyle.merge(style: TextStyle(color: p.text), child: IconTheme.merge(data: IconThemeData(color: p.text), child: child)),
    );
  }
}

/// A widget's small caps header: icon, title, something on the right.
class WidgetHeader extends StatelessWidget {
  const WidgetHeader({super.key, required this.icon, required this.title, this.trailing});
  final IconData icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    return Row(children: [
      Icon(icon, size: 14, color: p.accent),
      const SizedBox(width: 6),
      Expanded(
        child: Text(title.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, letterSpacing: 1.2, fontWeight: FontWeight.w600, color: p.dimText)),
      ),
      if (trailing != null) DefaultTextStyle.merge(style: TextStyle(fontSize: 11, color: p.dimText), child: trailing!),
    ]);
  }
}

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
    final track = ShellState.instance.palette.text.withValues(alpha: 0.12);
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
