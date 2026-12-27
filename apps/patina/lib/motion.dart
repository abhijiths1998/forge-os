// The Motion page: how windows open, close, go to the dock and settle
// (de/docs/design/still-water/MOTION.md). It writes theme.json's `motion`,
// which hearth-comp reads live; no `motion` is Still Water's own calm motion.
// The choice is the desktop's, not a theme's: picking a theme keeps it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'motion_effects.dart';

/// theme.json's keys that a change of theme leaves alone.
const motionKeys = {'motion', 'animations'};

/// `t` with the motion the desktop has now, whatever `t` came with.
ForgeTheme keepMotion(ForgeTheme t) {
  final now = ForgeTheme.current()?.extra ?? const {};
  return t.copyWith(extra: {
    for (final e in t.extra.entries)
      if (!motionKeys.contains(e.key)) e.key: e.value,
    for (final k in motionKeys)
      if (now.containsKey(k)) k: now[k],
  });
}

/// What the page edits. A null part moves as Still Water does.
class MotionChoice {
  const MotionChoice({this.off = false, this.open, this.close, this.minimise, this.bounce, this.speed = 100});

  factory MotionChoice.of(ForgeTheme t) {
    final m = t.extra['motion'], a = t.extra['animations'];
    String? named(String key, Iterable<String> of) {
      final v = m is Map ? m[key] : null;
      return v == 'random' || of.contains(v) ? v as String : null;
    }

    double? number(String key, double lo, double hi) {
      final v = m is Map ? m[key] : null;
      return v is num ? v.toDouble().clamp(lo, hi).toDouble() : null;
    }

    return MotionChoice(
      off: a == false || a == 0,
      open: named('open', showEffects.keys),
      close: named('close', showEffects.keys),
      minimise: named('minimise', hideEffects.keys),
      bounce: number('bounce', 0, 100),
      speed: number('speed', 10, 200) ?? 100,
    );
  }

  static const stillWater = MotionChoice();
  static const glass = MotionChoice(open: 'drop', close: 'shatter', minimise: 'pour', bounce: 42);

  final bool off;
  final String? open, close, minimise;
  final double? bounce;
  final double speed;

  /// The page's bounce, for effects when none is set.
  double get effectBounce => bounce ?? 42;

  String? part(MotionPart p) => switch (p) { MotionPart.open => open, MotionPart.close => close, MotionPart.minimise => minimise };

  MotionChoice withPart(MotionPart p, String? effect) => MotionChoice(
        open: p == MotionPart.open ? effect : open,
        close: p == MotionPart.close ? effect : close,
        minimise: p == MotionPart.minimise ? effect : minimise,
        bounce: bounce,
        speed: speed,
      );

  MotionChoice withBounce(double? v) => MotionChoice(off: off, open: open, close: close, minimise: minimise, bounce: v, speed: speed);
  MotionChoice withSpeed(double v) => MotionChoice(off: off, open: open, close: close, minimise: minimise, bounce: bounce, speed: v);
  MotionChoice turnedOff() => MotionChoice(off: true, open: open, close: close, minimise: minimise, bounce: bounce, speed: speed);

  /// theme.json's `motion`, or null for Still Water's.
  Map<String, Object>? toJson() => open == null && close == null && minimise == null && bounce == null
      ? null
      : {
          'open': ?open,
          'close': ?close,
          'minimise': ?minimise,
          'bounce': ?bounce?.round(),
          'speed': speed.round(),
        };

  /// `t` moving like this.
  ForgeTheme on(ForgeTheme t) {
    final motion = toJson();
    return t.copyWith(extra: {
      for (final e in t.extra.entries)
        // A speed of the animations as a whole stays, unless it was "off".
        if (e.key != 'motion' && !(e.key == 'animations' && (off || e.value == false || e.value == 0))) e.key: e.value,
      'motion': ?motion,
      if (off) 'animations': 0,
    });
  }

  @override
  bool operator ==(Object other) => other is MotionChoice && off == other.off && jsonEncode(toJson()) == jsonEncode(other.toJson());

  @override
  int get hashCode => Object.hash(off, jsonEncode(toJson()));
}

enum MotionPart { open, close, minimise }

const _names = {
  MotionPart.open: 'Open',
  MotionPart.close: 'Close',
  MotionPart.minimise: 'Minimise',
};

class MotionPage extends StatefulWidget {
  const MotionPage({super.key, required this.theme, required this.onTheme});

  final ForgeTheme theme;

  /// The theme with the new motion, already written.
  final void Function(ForgeTheme) onTheme;

  @override
  State<MotionPage> createState() => _MotionPageState();
}

class _MotionPageState extends State<MotionPage> {
  final _preview = GlobalKey<MotionPreviewState>();
  late MotionChoice _choice = MotionChoice.of(widget.theme);
  MotionPart _part = MotionPart.open;
  Timer? _write;

  @override
  void didUpdateWidget(MotionPage old) {
    super.didUpdateWidget(old);
    if (_write == null) _choice = MotionChoice.of(widget.theme);
  }

  @override
  void dispose() {
    if (_write != null) {
      _write!.cancel();
      _save();
    }
    super.dispose();
  }

  ForgeTheme _save() {
    _write = null;
    // From the file: the wallpaper's colours may have moved on.
    final t = _choice.on(ForgeTheme.current() ?? widget.theme);
    t.writeTo(ForgeTheme.currentFile);
    return t;
  }

  void _set(MotionChoice c, {bool play = true, bool later = false}) {
    setState(() => _choice = c);
    _write?.cancel();
    if (later) {
      _write = Timer(const Duration(milliseconds: 140), () => widget.onTheme(_save()));
    } else {
      widget.onTheme(_save());
    }
    if (play) WidgetsBinding.instance.addPostFrameCallback((_) => _preview.currentState?.play());
  }

  /// The real thing: this window to the dock and back, or a small window that
  /// opens and closes by itself.
  Future<void> _try() async {
    if (_write != null) {
      _write!.cancel();
      widget.onTheme(_save());
    }
    // The compositor reads the file as it changes.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    try {
      if (_part != MotionPart.minimise) {
        await Process.start(Platform.resolvedExecutable, ['--motion-demo', '${(900 + 95000 / _choice.speed).round()}'], mode: ProcessStartMode.detached);
        return;
      }
      final state = await Process.run('hearthctl', ['state']);
      final me = RegExp(r'^\s*\[(\d+)\].*\bfocused\b', multiLine: true).firstMatch('${state.stdout}')?.group(1);
      if (me == null) return;
      await Process.run('hearthctl', ['minimize', me]);
      await Future<void>.delayed(Duration(milliseconds: (400 + 80000 / _choice.speed).round()));
      await Process.run('hearthctl', ['focus', me]);
    } on ProcessException {
      // Not in ForgeDE: the preview has to do.
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.of(widget.theme);
    final c = _choice;
    final effects = _part == MotionPart.minimise ? hideEffects.keys : showEffects.keys;
    final preset = c.off
        ? 'off'
        : c == MotionChoice.stillWater
            ? 'calm'
            : c == MotionChoice.glass
                ? 'glass'
                : '';
    Widget padded(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: child);
    return ListView(padding: const EdgeInsets.fromLTRB(4, 22, 4, 28), children: [
      padded(Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 10,
        children: [
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Motion', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text)),
            Text('How windows move; it applies at once and stays when you change theme',
                style: TextStyle(fontSize: 13, color: p.dimText)),
          ]),
          Segmented<String>(
            palette: p,
            options: const {'calm': 'Still Water', 'glass': 'Glass', 'off': 'Off'},
            value: preset,
            onChanged: (v) => _set(switch (v) {
              'calm' => MotionChoice.stillWater,
              'glass' => MotionChoice.glass,
              _ => c.turnedOff(),
            }),
          ),
        ],
      )),
      const SizedBox(height: 16),
      padded(MotionPreview(key: _preview, palette: p, part: _part, choice: c)),
      const SizedBox(height: 14),
      padded(Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 10,
        children: [
          Segmented<MotionPart>(
            palette: p,
            options: _names,
            value: _part,
            onChanged: (v) {
              setState(() => _part = v);
              WidgetsBinding.instance.addPostFrameCallback((_) => _preview.currentState?.play());
            },
          ),
          PillButton(palette: p, label: _part == MotionPart.minimise ? 'Try it on this window' : 'Try it on a real window', icon: Icons.play_arrow_rounded, onTap: c.off ? null : _try),
        ],
      )),
      const SizedBox(height: 12),
      padded(Wrap(spacing: 8, runSpacing: 8, children: [
        for (final e in [null, ...effects, 'random'])
          _EffectTile(
            palette: p,
            effect: e,
            hide: _part == MotionPart.minimise,
            selected: !c.off && c.part(_part) == e,
            onTap: () => _set(c.withPart(_part, e)),
          ),
      ])),
      const SizedBox(height: 20),
      padded(Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Springy windows', style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
            Text('Snapping, maximising and restoring spring into place; a dragged window leans and can be thrown',
                style: TextStyle(color: p.dimText, fontSize: 12)),
          ]),
        ),
        const SizedBox(width: 12),
        Switch(value: c.bounce != null, onChanged: c.off ? null : (on) => _set(c.withBounce(on ? 42 : null), play: false)),
      ])),
      const SizedBox(height: 10),
      if (c.bounce != null) ...[
        padded(Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SizedBox(height: 84, child: CustomPaint(size: Size.infinite, painter: _Curve(c.effectBounce, p.accent, p.dimText))),
          ),
        )),
        const SizedBox(height: 6),
        ForgeSlider(
          palette: p,
          label: 'Bounce',
          value: c.effectBounce,
          min: 0,
          max: 100,
          divisions: 100,
          format: (v) => '${v.round()}%',
          hint: 'How far a window swings past its place before it settles',
          onChanged: (v) => _set(c.withBounce(v), play: false, later: true),
          onChangeEnd: (_) => _preview.currentState?.play(),
        ),
      ],
      if (c.toJson() != null)
        ForgeSlider(
          palette: p,
          label: 'Speed',
          value: c.speed,
          min: 10,
          max: 200,
          divisions: 38,
          format: (v) => '${v.round()}%',
          hint: '10% shows every piece; 100% is as designed',
          onChanged: (v) => _set(c.withSpeed(v), play: false, later: true),
          onChangeEnd: (_) => _preview.currentState?.play(),
        ),
    ]);
  }
}

String effectName(String? e) => e == null ? 'Still Water' : e[0].toUpperCase() + e.substring(1);

/// One effect: its name under a picture of it part of the way.
class _EffectTile extends StatelessWidget {
  const _EffectTile({required this.palette, required this.effect, required this.hide, required this.selected, required this.onTap});

  final ForgePalette palette;
  final String? effect;
  final bool hide, selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Semantics(
      button: true,
      selected: selected,
      child: Pressable(
        palette: p,
        child: Material(
          color: selected ? p.accent.withAlpha(50) : p.hover,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: selected ? p.accent : Colors.transparent, width: 1.5),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 104,
              height: 88,
              child: Column(children: [
                Expanded(
                  child: effect == 'random'
                      ? Center(child: Icon(Icons.shuffle_rounded, size: 26, color: selected ? p.accent : p.dimText))
                      : CustomPaint(size: Size.infinite, painter: _Still(effect ?? calm, hide, selected ? p.accent : p.dimText)),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(effectName(effect), style: TextStyle(color: p.text, fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The effect's pieces part of the way, in one colour.
class _Still extends CustomPainter {
  _Still(this.effect, this.hide, this.colour);
  final String effect;
  final bool hide;
  final Color colour;

  static const _at = {'drop': .3, 'screen': .5, 'blinds': .5, 'slices': .4, 'shatter': .3, 'swirl': .4, 'pour': .42, 'shrink': .5, 'stream': .5, 'spin': .36, 'pop': .3, calm: .4};

  @override
  void paint(Canvas canvas, Size size) {
    const scene = Size(560, 400);
    const window = Rect.fromLTWH(90, 60, 380, 250);
    final k = math.min(size.width / scene.width, size.height / scene.height);
    canvas.clipRect(Offset.zero & size);
    canvas.translate((size.width - scene.width * k) / 2, (size.height - scene.height * k) / 2);
    canvas.scale(k);
    // Where it was.
    canvas.drawRRect(
        RRect.fromRectAndRadius(window, const Radius.circular(26)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..color = colour.withValues(alpha: .3));
    final list = patches(effect,
        hide: hide, p: _at[effect] ?? .45, into: false, bounce: 42, window: window, icon: const Rect.fromLTWH(262, 350, 40, 40), screenHeight: 400, seed: 5);
    // Pieces equally opaque in one go: no seams between them.
    final by = <double, Path>{};
    for (final q in list) {
      (by[q.alpha.clamp(0.0, 1.0)] ??= Path()).addPolygon(q.dst, true);
    }
    for (final MapEntry(key: alpha, value: path) in by.entries) {
      canvas.drawPath(path, Paint()..color = colour.withValues(alpha: alpha * .85));
    }
  }

  @override
  bool shouldRepaint(_Still old) => old.effect != effect || old.hide != hide || old.colour != colour;
}

/// The spring over .9 s, as the page draws it.
class _Curve extends CustomPainter {
  _Curve(this.bounce, this.line, this.goal);
  final double bounce;
  final Color line, goal;

  @override
  void paint(Canvas canvas, Size size) {
    double y(double v) => size.height * (.95 - v * .667);
    for (var x = 0.0; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, y(1)), Offset(x + 3, y(1)), Paint()..color = goal.withValues(alpha: .5));
    }
    final at = springCurve(bounce, .9, 90);
    canvas.drawPath(
        Path()..addPolygon([for (final (i, v) in at.indexed) Offset(size.width * i / 90, y(v))], false),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = line);
  }

  @override
  bool shouldRepaint(_Curve old) => old.bounce != bounce || old.line != line || old.goal != goal;
}

/// A small desktop whose window plays the chosen effect. Still at rest.
class MotionPreview extends StatefulWidget {
  const MotionPreview({super.key, required this.palette, required this.part, required this.choice});

  final ForgePalette palette;
  final MotionPart part;
  final MotionChoice choice;

  @override
  State<MotionPreview> createState() => MotionPreviewState();
}

class MotionPreviewState extends State<MotionPreview> with SingleTickerProviderStateMixin {
  static const desk = Size(1180, 520);
  static const window = Rect.fromLTWH(340, 48, 500, 330);
  static const icon = Rect.fromLTWH(571, 456, 38, 38);

  late final AnimationController _run = AnimationController(vsync: this);
  final _random = math.Random();
  ui.Image? _picture;
  Object? _pictureFor;
  String _effect = calm, _last = '';
  int _seed = 1;

  /// Goes away first, then comes back (close, minimise); else only comes.
  bool _leaves = false;

  @override
  void dispose() {
    _run.dispose();
    _picture?.dispose();
    super.dispose();
  }

  double _secs(String e, bool hide) => (hide ? hideEffects[e] : showEffects[e]) ?? calmSecs;

  void play() {
    if (!mounted) return;
    final c = widget.choice;
    if (c.off) {
      _run.value = 1;
      return;
    }
    final hide = widget.part == MotionPart.minimise;
    var e = c.part(widget.part) ?? calm;
    if (e == 'random') {
      final all = [for (final n in (hide ? hideEffects : showEffects).keys) if (n != _last) n];
      e = _last = all[_random.nextInt(all.length)];
    }
    setState(() {
      _effect = e;
      _seed = _random.nextInt(1 << 30);
      _leaves = widget.part != MotionPart.open;
    });
    final one = _secs(e, hide) * 1000 / (e == calm ? 1 : c.speed / 100);
    _run.duration = Duration(milliseconds: _leaves ? (one * 2 + _pause).round() : one.round());
    _run.forward(from: 0);
  }

  static const _pause = 350.0;

  /// (how far gone, coming in by its own curve).
  (double, bool) _at() {
    if (!_run.isAnimating) return (0, false);
    final total = _run.duration!.inMicroseconds / 1000, t = _run.value * total;
    if (!_leaves) return (1 - t / total, true);
    final one = (total - _pause) / 2;
    if (t < one) return (t / one, false);
    if (t < one + _pause) return (1, false);
    // Back from the dock the way it went; a closed one opens again.
    return (1 - (t - one - _pause) / one, widget.part == MotionPart.close);
  }

  ui.Image _paintWindow(ForgePalette p, double scale) {
    final key = (p.dark, p.dimText, p.accent, scale);
    if (_picture != null && _pictureFor == key) return _picture!;
    _pictureFor = key;
    _picture?.dispose();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(scale);
    final box = Offset.zero & window.size;
    final round = RRect.fromRectAndRadius(box, const Radius.circular(18));
    c.clipRRect(round);
    c.drawRect(box, Paint()..color = (p.dark ? const Color(0xFF3B4068) : const Color(0xFFE9F2EF)).withValues(alpha: .86));
    for (final (i, colour) in [p.accent, p.dimText, p.dimText].indexed) {
      c.drawCircle(Offset(24.0 + i * 20, 22), 6, Paint()..color = colour.withValues(alpha: i == 0 ? 1 : .5));
    }
    // A picture: sky, sun and dunes.
    final view = Rect.fromLTWH(12, 44, box.width - 24, box.height - 56);
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(view, const Radius.circular(10)));
    c.drawRect(
        view,
        Paint()
          ..shader = ui.Gradient.linear(view.topCenter, view.bottomCenter, const [Color(0xFF2F6FB5), Color(0xFFFFC79A), Color(0xFFFFE9CF)], const [0, .5, .7]));
    c.drawCircle(view.topLeft + Offset(view.width * .68, view.height * .42), 26, Paint()..color = const Color(0xFFFFF8EA));
    for (final (y, colour) in [(.58, const Color(0xFFF3A26C)), (.72, const Color(0xFFD9602F)), (.87, const Color(0xFF6B1F36))]) {
      final top = view.top + view.height * y;
      c.drawPath(
          Path()
            ..moveTo(view.left, top)
            ..quadraticBezierTo(view.left + view.width * .25, top - 34, view.left + view.width * .5, top)
            ..quadraticBezierTo(view.left + view.width * .75, top + 28, view.right, top - 14)
            ..lineTo(view.right, view.bottom)
            ..lineTo(view.left, view.bottom)
            ..close(),
          Paint()..color = colour);
    }
    c.restore();
    c.drawRRect(
        round.deflate(.75),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Colors.white.withValues(alpha: .35));
    final picture = rec.endRecording();
    _picture = picture.toImageSync((box.width * scale).ceil(), (box.height * scale).ceil());
    picture.dispose();
    return _picture!;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return Semantics(
      label: 'A preview of the effect. Click to play it again.',
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: play,
          child: SizedBox(
            height: 290,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: LayoutBuilder(builder: (context, box) {
                final scale = _Desk.scale(box.biggest);
                return AnimatedBuilder(
                  animation: _run,
                  builder: (context, _) {
                    final (at, into) = _at();
                    return CustomPaint(
                      size: Size.infinite,
                      painter: _Desk(
                        palette: p,
                        picture: _paintWindow(p, (scale * MediaQuery.devicePixelRatioOf(context)).clamp(.25, 3)),
                        list: patches(_effect,
                            hide: widget.part == MotionPart.minimise,
                            p: at,
                            into: into,
                            bounce: widget.choice.effectBounce,
                            window: window,
                            icon: icon,
                            screenHeight: desk.height,
                            seed: _seed),
                      ),
                    );
                  },
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _Desk extends CustomPainter {
  _Desk({required this.palette, required this.picture, required this.list});
  final ForgePalette palette;
  final ui.Image picture;
  final List<Patch> list;

  /// The whole height, unless that cuts into the window's own room.
  static double scale(Size size) => math.min(size.height / MotionPreviewState.desk.height, size.width / 620);

  @override
  void paint(Canvas canvas, Size size) {
    const desk = MotionPreviewState.desk, icon = MotionPreviewState.icon;
    // The desk in the middle, its backdrop out to the sides.
    final k0 = scale(size);
    canvas.translate((size.width - desk.width * k0) / 2, (size.height - desk.height * k0) / 2);
    canvas.scale(k0);
    final all = Rect.fromCenter(center: desk.center(Offset.zero), width: size.width / k0, height: size.height / k0);
    canvas.drawRect(
        all,
        Paint()
          ..shader = ui.Gradient.linear(
              all.topCenter,
              all.bottomCenter,
              palette.dark
                  ? const [Color(0xFF1E2A55), Color(0xFF6E5A86), Color(0xFFB07A78), Color(0xFF2B2F55)]
                  : const [Color(0xFF9FD0D6), Color(0xFFDDEBE4), Color(0xFFBFDCD6), Color(0xFF6FA9A8)],
              const [0, .5, .66, 1]));
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: icon.center, width: 212, height: 58), const Radius.circular(20)),
        Paint()..color = Colors.white.withValues(alpha: palette.dark ? .16 : .4));
    for (final (i, colour) in [palette.dimText, palette.accent, palette.dimText].indexed) {
      canvas.drawRRect(RRect.fromRectAndRadius(icon.translate((i - 1) * 56, 0).inflate(3), const Radius.circular(12)),
          Paint()..color = colour.withValues(alpha: i == 1 ? 1 : .5));
    }

    final at = <Offset>[], from = <Offset>[], look = <Color>[], glow = <Color>[];
    final k = picture.width / MotionPreviewState.window.width;
    var white = false;
    for (final q in list) {
      white |= q.glow > 0;
      for (var i = 1; i < q.src.length - 1; i++) {
        for (final j in [0, i, i + 1]) {
          at.add(q.dst[j]);
          from.add(q.src[j] * k);
          final alpha = q.alpha.clamp(0.0, 1.0);
          look.add(Color.fromRGBO(255, 255, 255, alpha));
          glow.add(Color.fromRGBO(255, 255, 255, alpha * q.glow.clamp(0.0, 1.0)));
        }
      }
    }
    if (at.isEmpty) return;
    final shader = ui.ImageShader(picture, TileMode.clamp, TileMode.clamp, Matrix4.identity().storage, filterQuality: FilterQuality.medium);
    canvas.drawVertices(ui.Vertices(VertexMode.triangles, at, textureCoordinates: from, colors: look), BlendMode.modulate, Paint()..shader = shader);
    if (white) canvas.drawVertices(ui.Vertices(VertexMode.triangles, at, colors: glow), BlendMode.dst, Paint());
  }

  @override
  bool shouldRepaint(_Desk old) => true;
}

/// `--motion-demo MS`: a small window that closes itself, for "Try it".
class MotionDemo extends StatefulWidget {
  const MotionDemo({super.key, required this.ms});
  final int ms;

  @override
  State<MotionDemo> createState() => _MotionDemoState();
}

class _MotionDemoState extends State<MotionDemo> {
  @override
  void initState() {
    super.initState();
    // From when it is first seen, not from when it started loading.
    WidgetsBinding.instance.addPostFrameCallback((_) => Timer(Duration(milliseconds: widget.ms), () => exit(0)));
  }

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.current();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Window motion',
      color: Colors.transparent,
      theme: p.materialTheme(),
      home: Scaffold(
        backgroundColor: p.window,
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.animation_rounded, size: 56, color: p.accent),
            const SizedBox(height: 12),
            Text('This is how windows open', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: p.text)),
            Text('and, in a moment, how they close', style: TextStyle(fontSize: 14, color: p.dimText)),
          ]),
        ),
      ),
    );
  }
}
