// How each kind of transition looks: the slide before and the one coming,
// drawn at [progress] from 0 to 1. Directions are PowerPoint's: the way the
// movement goes ("l": leftwards, so from the right).
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../doc/transitions.dart';

/// The kinds "Any of these" picks from.
const _any = ['fade', 'push', 'wipe', 'split', 'cover', 'pull', 'randomBar', 'circle', 'diamond', 'plus', 'wedge', 'wheel', 'zoom', 'dissolve', 'blinds', 'checker', 'comb', 'strips'];

/// [t] as it is to be played: "Any of these" settled, and a kind that cannot
/// be drawn here as a fade.
Transition playable(Transition t, Random random) {
  if (t.prefix == 'p' && t.effect == 'random') return Transition(_any[random.nextInt(_any.length)], milliseconds: t.time.inMilliseconds);
  const known = {'cut', 'newsflash', ..._any};
  if (t.prefix == 'p' && known.contains(t.effect)) return t;
  return Transition('fade', milliseconds: t.time.inMilliseconds);
}

class TransitionPainter extends CustomPainter {
  TransitionPainter({required this.from, required this.to, required this.transition, required this.progress, this.aspect}) : super(repaint: progress);

  /// The slide going (black if null) and the one coming.
  final ui.Image? from, to;
  final Transition? transition;
  final Animation<double> progress;
  final double? aspect;

  /// Where a slide sits in [size].
  Rect place(Size size) {
    final a = aspect ?? (to == null ? 16 / 9 : to!.width / to!.height);
    final w = min(size.width, size.height * a);
    return Rect.fromCenter(center: size.center(Offset.zero), width: w, height: w / a);
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Black is what a projector shows of nothing: not the theme's colour.
    final black = Paint()..color = Colors.black;
    canvas.drawRect(Offset.zero & size, black);
    final r = place(size);
    canvas.clipRect(r);
    final p = progress.value, t = transition;

    void slide(ui.Image? image, {Offset shift = Offset.zero, double opacity = 1}) {
      final at = r.shift(shift);
      if (image == null) {
        canvas.drawRect(at, Paint()..color = Colors.black.withValues(alpha: opacity));
        return;
      }
      // Without the outermost line of pixels: there LibreOffice draws the
      // edge of its page.
      canvas.drawImageRect(image, Rect.fromLTWH(1, 1, image.width - 2.0, image.height - 2.0), at,
          Paint()
            ..color = Color.fromRGBO(0, 0, 0, opacity)
            ..filterQuality = FilterQuality.medium);
    }

    void revealed(Path shape, {Offset shift = Offset.zero}) {
      canvas.save();
      canvas.clipPath(shape);
      slide(to, shift: shift);
      canvas.restore();
    }

    if (t == null || t.effect == 'cut' || p >= 1) {
      // Through black: the first half of its time is dark.
      if (t?.effect == 'cut' && t!.options['thruBlk'] != null && p < 0.5) return;
      slide(to);
      return;
    }
    final dir = t.options['dir'] ?? '';
    final vertical = dir == 'vert';
    final way = Offset(
      dir.startsWith('r') ? 1 : dir.startsWith('l') || dir.isEmpty ? -1 : 0,
      dir == 'u' || dir.endsWith('u') ? -1 : dir == 'd' || dir.endsWith('d') ? 1 : 0,
    );
    final move = Offset(way.dx * r.width, way.dy * r.height);
    final centre = r.center;
    // Large enough that a shape grown to it covers the corners.
    final reach = Offset(r.width, r.height).distance / 2;

    switch (t.effect) {
      case 'fade':
        if (t.options['thruBlk'] != null) {
          if (p < 0.5) {
            slide(from);
            canvas.drawRect(r, Paint()..color = Colors.black.withValues(alpha: p * 2));
          } else {
            slide(to, opacity: p * 2 - 1);
          }
        } else {
          slide(from);
          slide(to, opacity: p);
        }
      case 'push':
        slide(from, shift: move * p);
        slide(to, shift: move * (p - 1));
      case 'cover':
        slide(from);
        slide(to, shift: move * (p - 1));
      case 'pull':
        slide(to);
        slide(from, shift: move * p);
      case 'wipe':
        slide(from);
        final grown = Rect.fromLTWH(
          way.dx < 0 ? r.right - r.width * p : r.left,
          way.dy < 0 ? r.bottom - r.height * p : r.top,
          way.dx != 0 ? r.width * p : r.width,
          way.dy != 0 ? r.height * p : r.height,
        );
        revealed(Path()..addRect(grown));
      case 'split':
        final upright = t.options['orient'] == 'vert';
        final length = upright ? r.width : r.height;
        Rect band(double a, double b) => upright ? Rect.fromLTRB(r.left + a, r.top, r.left + b, r.bottom) : Rect.fromLTRB(r.left, r.top + a, r.right, r.top + b);
        slide(from);
        revealed(dir == 'in'
            ? (Path()
              ..addRect(band(0, length / 2 * p))
              ..addRect(band(length - length / 2 * p, length)))
            : (Path()..addRect(band(length / 2 * (1 - p), length / 2 * (1 + p)))));
      case 'zoom':
        slide(from);
        if (dir == 'in') {
          revealed(Path()
            ..fillType = PathFillType.evenOdd
            ..addRect(r)
            ..addRect(Rect.fromCenter(center: centre, width: r.width * (1 - p), height: r.height * (1 - p))));
        } else {
          revealed(Path()..addRect(Rect.fromCenter(center: centre, width: r.width * p, height: r.height * p)));
        }
      case 'circle':
        slide(from);
        revealed(Path()..addOval(Rect.fromCircle(center: centre, radius: reach * p)));
      case 'diamond':
        slide(from);
        final d = (r.width + r.height) / 2 * p;
        revealed(Path()..addPolygon([centre + Offset(0, -d), centre + Offset(d, 0), centre + Offset(0, d), centre + Offset(-d, 0)], true));
      case 'plus':
        slide(from);
        revealed(Path()
          ..addRect(Rect.fromCenter(center: centre, width: r.width * p, height: r.height))
          ..addRect(Rect.fromCenter(center: centre, width: r.width, height: r.height * p)));
      case 'wedge' || 'wheel':
        slide(from);
        final spokes = t.effect == 'wedge' ? 1 : (int.tryParse(t.options['spokes'] ?? '') ?? 4).clamp(1, 16);
        final circle = Rect.fromCircle(center: centre, radius: reach);
        final path = Path();
        for (var i = 0; i < spokes; i++) {
          final start = -pi / 2 + i * 2 * pi / spokes;
          final sweep = 2 * pi / spokes * p;
          // A wedge opens from the top both ways at once.
          path
            ..moveTo(centre.dx, centre.dy)
            ..arcTo(circle, t.effect == 'wedge' ? start - sweep / 2 : start, sweep, false)
            ..close();
        }
        revealed(path);
      case 'blinds':
        slide(from);
        const n = 8;
        final path = Path();
        for (var i = 0; i < n; i++) {
          path.addRect(vertical
              ? Rect.fromLTWH(r.left + i * r.width / n, r.top, r.width / n * p + 0.5 * p, r.height)
              : Rect.fromLTWH(r.left, r.top + i * r.height / n, r.width, r.height / n * p + 0.5 * p));
        }
        revealed(path);
      case 'comb':
        slide(from);
        const n = 10;
        for (var i = 0; i < n; i++) {
          final strip = vertical ? Rect.fromLTWH(r.left + i * r.width / n, r.top, r.width / n + 0.5, r.height) : Rect.fromLTWH(r.left, r.top + i * r.height / n, r.width, r.height / n + 0.5);
          final side = i.isEven ? 1.0 : -1.0;
          final off = vertical ? Offset(0, side * r.height * (1 - p)) : Offset(side * r.width * (1 - p), 0);
          revealed(Path()..addRect(strip.shift(off)), shift: off);
        }
      case 'checker':
        slide(from);
        const across = 10, down = 8;
        final w = r.width / across, h = r.height / down;
        final path = Path();
        for (var y = 0; y < down; y++) {
          for (var x = vertical ? 0 : -1; x < across; x++) {
            // Every other row (or column) starts half a turn later.
            final late = (x + y).isOdd ? 0.5 : 0.0;
            final q = ((p - late * 0.66) / 0.67).clamp(0.0, 1.0);
            path.addRect(vertical ? Rect.fromLTWH(r.left + x * w, r.top + y * h, w + 0.5, h * q + 0.5 * q) : Rect.fromLTWH(r.left + x * w, r.top + y * h, w * q + 0.5 * q, h + 0.5));
          }
        }
        revealed(path);
      case 'randomBar':
        slide(from);
        const n = 90;
        final order = List.generate(n, (i) => i)..shuffle(Random(7));
        final path = Path();
        for (var i = 0; i < (n * p).round(); i++) {
          path.addRect(vertical
              ? Rect.fromLTWH(r.left + order[i] * r.width / n, r.top, r.width / n + 0.5, r.height)
              : Rect.fromLTWH(r.left, r.top + order[i] * r.height / n, r.width, r.height / n + 0.5));
        }
        revealed(path);
      case 'dissolve':
        slide(from);
        const across = 48, down = 27;
        final order = List.generate(across * down, (i) => i)..shuffle(Random(7));
        final path = Path();
        for (var i = 0; i < (order.length * p).round(); i++) {
          path.addRect(Rect.fromLTWH(r.left + order[i] % across * r.width / across, r.top + order[i] ~/ across * r.height / down, r.width / across + 0.5, r.height / down + 0.5));
        }
        revealed(path);
      case 'strips':
        // A slanted edge in steps, from one corner to the other.
        slide(from);
        const n = 24;
        final path = Path();
        final toRight = dir.startsWith('r'), toDown = dir.endsWith('d');
        for (var i = 0; i < n; i++) {
          final w = r.width * (p * 2 - (toDown ? i : n - 1 - i) / n).clamp(0.0, 1.0);
          path.addRect(Rect.fromLTWH(toRight ? r.left : r.right - w, r.top + i * r.height / n, w, r.height / n + 0.5));
        }
        revealed(path);
      case 'newsflash':
        slide(from);
        canvas.save();
        canvas.translate(centre.dx, centre.dy);
        canvas.rotate((1 - p) * 4 * pi);
        canvas.scale(p);
        canvas.translate(-centre.dx, -centre.dy);
        slide(to);
        canvas.restore();
      default:
        slide(from);
        slide(to, opacity: p);
    }
  }

  @override
  bool shouldRepaint(TransitionPainter old) => old.from != from || old.to != to || old.transition != transition || old.progress != progress;
}
