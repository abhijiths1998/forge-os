// The window effects as the Motion page's preview plays them: the same
// movements hearth-comp draws (de/crates/hearth-comp/src/motion.rs, from
// de/docs/design/still-water/motion/motion.html). Change one, change both.
//
// `p` runs from 0 (the whole window) to 1 (gone).
import 'dart:math' as math;
import 'dart:ui';

/// theme.json's names, in the page's order, and seconds at speed 100 %.
const showEffects = {
  'pop': .38, 'drop': .62, 'fold': .5, 'screen': .46,
  'blinds': .62, 'slices': .58, 'shatter': .95, 'swirl': .85,
};
const hideEffects = {'pour': .62, 'shrink': .32, 'fold': .46, 'stream': .8, 'spin': .62};

/// Today's own motion, for a part theme.json doesn't name.
const calm = 'calm';
const calmSecs = .24;

/// A patch of the window: corners in the window, the same corners on the
/// screen, how opaque, and how white (the Screen effect).
class Patch {
  const Patch(this.src, this.dst, this.alpha, [this.glow = 0]);
  final List<Offset> src, dst;
  final double alpha, glow;
}

typedef _V = ({double x, double y, double z});

double _clamp(double v, double a, double b) => v < a ? a : (v > b ? b : v);
double _lerp(double a, double b, double t) => a + (b - a) * t;
double _smooth(double t) {
  t = _clamp(t, 0, 1);
  return t * t * (3 - 2 * t);
}

/// Staggers the pieces.
double _wait(double p, double d, double k) => _smooth(p * (1 + k) - d * k);
double _pow(double v, int n) => math.pow(v, n).toDouble();
double _rad(double deg) => deg * math.pi / 180;

_V _rotX(_V p, double a) => (x: p.x, y: p.y * math.cos(a) - p.z * math.sin(a), z: p.y * math.sin(a) + p.z * math.cos(a));
_V _rotY(_V p, double a) => (x: p.x * math.cos(a) + p.z * math.sin(a), y: p.y, z: -p.x * math.sin(a) + p.z * math.cos(a));
_V _rotZ(_V p, double a) => (x: p.x * math.cos(a) - p.y * math.sin(a), y: p.x * math.sin(a) + p.y * math.cos(a), z: p.z);

_V _rotAxis(_V p, _V axis, double a) {
  final n = math.sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z);
  if (n < 1e-9) return p;
  final (x, y, z) = (axis.x / n, axis.y / n, axis.z / n);
  final s = math.sin(a), c = math.cos(a), dot = x * p.x + y * p.y + z * p.z;
  return (
    x: p.x * c + (y * p.z - z * p.y) * s + x * dot * (1 - c),
    y: p.y * c + (z * p.x - x * p.z) * s + y * dot * (1 - c),
    z: p.z * c + (x * p.y - y * p.x) * s + z * dot * (1 - c),
  );
}

/// `v` (from `origin`) seen from `d` away (0: flat), scaled by `s`.
Offset _seen(_V v, Offset origin, [double d = 0, double s = 1]) {
  final w = d > 0 ? math.max(.01, (d - v.z) / d) : 1.0;
  return origin + Offset(v.x, v.y) * (s / w);
}

/// How far Pop, Drop and Fold are from whole; coming in, they overshoot.
double away(double g, bool into, double bounce) {
  final t = 1 - g, b = bounce / 100 * 2.6;
  return into ? -((b + 1) * _pow(t - 1, 3) + b * _pow(t - 1, 2)) : g * g * (1.4 - .4 * g);
}

/// The spring for snapping and dragging: where it is at `n` + 1 moments of
/// `secs`, on its way from 0 to 1.
List<double> springCurve(double bounce, double secs, int n) {
  const f = 16.5;
  final k = f * f, c = 2 * (1 - .0068 * bounce) * f, h = secs / n / 8;
  var x = 0.0, v = 0.0;
  return [
    for (var i = 0; i <= n; i++)
      () {
        final at = x;
        for (var s = 0; s < 8; s++) {
          v += ((1 - x) * k - v * c) * h;
          x += v * h;
        }
        return at;
      }(),
  ];
}

/// The patches of `effect` at `p`, back to front. `seed` scatters the pieces.
List<Patch> patches(
  String effect, {
  required bool hide,
  required double p,
  required bool into,
  required double bounce,
  required Rect window,
  required Rect icon,
  required double screenHeight,
  required int seed,
}) {
  if (p >= 1) return const [];
  final w = window.width, h = window.height, mid = window.center;

  // The whole window as a fine grid, so perspective bends it properly.
  List<Patch> whole(double alpha, Offset Function(_V) place, [double glow = 0]) {
    const n = 8;
    Offset at(int i, int j) => Offset(w * i / n, h * j / n);
    return [
      for (var j = 0; j < n; j++)
        for (var i = 0; i < n; i++)
          () {
            final src = [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)];
            return Patch(src, [for (final c in src) place((x: c.dx - w / 2, y: c.dy - h / 2, z: 0))], alpha, glow);
          }(),
    ];
  }

  if (p <= 0) return whole(1, (v) => _seen(v, mid));
  if (hide) {
    if (effect == 'pour') return _pour(p, window, icon);
    if (effect == 'stream') return _scatter(effect, p, window, icon, seed);
    final e = _smooth(p);
    final arc = effect == 'spin' ? math.sin(e * math.pi) * -90 : 0.0;
    final at = Offset(_lerp(mid.dx, icon.center.dx, e), _lerp(mid.dy, icon.center.dy, effect == 'fold' ? e * e : e) + arc);
    final s = _lerp(1, icon.width / w, e);
    return whole(1 - _pow(e, 4), (v) => switch (effect) {
          'fold' => _seen(_rotX(v, _rad(-68 * math.sin(e * math.pi / 2))), at, 900, s),
          'spin' => _seen(_rotZ(_rotY(v, _rad(math.sin(e * math.pi) * 50)), _rad(e * 360)), at, 900, s),
          _ => _seen(v, at, 0, s),
        });
  }
  final a = away(p, into, bounce);
  switch (effect) {
    case 'pop':
      return whole(_clamp((1 - p) * 2.4, 0, 1), (v) => _seen(v, mid, 0, 1 - .3 * a));
    case 'drop':
      final dy = into ? -a * (window.bottom + 30) : a * (screenHeight - window.top + 80);
      return whole(1, (v) => _seen(_rotZ(v, _rad(a * (into ? -7 : 17))), mid + Offset(0, dy)));
    case 'fold':
      return whole(_clamp((1 - p) * 3, 0, 1), (v) {
        final q = _rotX(v, _rad(a * -86));
        return _seen((x: q.x, y: q.y - a * h * .22, z: q.z), mid, 1000);
      });
    case 'screen':
      final sy = _lerp(1, .012, _smooth(p / .6)), sx = _lerp(1, .004, _smooth((p - .55) / .45));
      return whole(1, (v) => mid + Offset(v.x * sx, v.y * sy), _smooth(p / .5));
    case 'blinds' || 'slices' || 'shatter' || 'swirl':
      return _scatter(effect, p, window, icon, seed);
    default:
      return whole(1 - _smooth(p), (v) => _seen(v, mid, 0, 1 - .04 * _smooth(p)));
  }
}

/// Every strip a trapezoid, so the sides stay smooth curves into the icon.
List<Patch> _pour(double p, Rect window, Rect icon) {
  const rows = 30, cols = 6;
  final a = _smooth(p / .46), b = _smooth((p - .16) / .84);
  final top = _lerp(window.top, icon.top, b), bottom = _lerp(window.bottom, icon.bottom, _smooth(p / .56));
  Offset at(int i, int j) {
    final y = _lerp(top, bottom, j / rows);
    final t = _smooth((y - window.top) / math.max(1, icon.top - window.top)) * a;
    return Offset(_lerp(_lerp(window.left, icon.left, t), _lerp(window.right, icon.right, t), i / cols), y);
  }

  Offset src(int i, int j) => Offset(window.width * i / cols, window.height * j / rows);
  final alpha = _clamp((1 - p) * 9, 0, 1);
  return [
    for (var j = 0; j < rows; j++)
      for (var i = 0; i < cols; i++)
        Patch([src(i, j), src(i + 1, j), src(i + 1, j + 1), src(i, j + 1)], [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)], alpha),
  ];
}

List<List<Offset>> _cut(String effect, double w, double h, math.Random rng) {
  List<List<Offset>> grid(int cols, int rows) => [
        for (var j = 0; j < rows; j++)
          for (var i = 0; i < cols; i++)
            [Offset(w * i / cols, h * j / rows), Offset(w * (i + 1) / cols, h * j / rows), Offset(w * (i + 1) / cols, h * (j + 1) / rows), Offset(w * i / cols, h * (j + 1) / rows)],
      ];
  switch (effect) {
    case 'blinds':
      return grid(1, 9);
    case 'slices':
      return grid(9, 1);
    case 'shatter':
      const c = 6, r = 4;
      double jitter(int k, int n) => k % n == 0 ? 0 : (rng.nextDouble() - .5) * .62;
      final at = [for (var j = 0; j <= r; j++) [for (var i = 0; i <= c; i++) Offset((i + jitter(i, c)) * w / c, (j + jitter(j, r)) * h / r)]];
      return [
        for (var j = 0; j < r; j++)
          for (var i = 0; i < c; i++)
            ...rng.nextBool()
                ? [[at[j][i], at[j][i + 1], at[j + 1][i]], [at[j][i + 1], at[j + 1][i + 1], at[j + 1][i]]]
                : [[at[j][i], at[j][i + 1], at[j + 1][i + 1]], [at[j][i], at[j + 1][i + 1], at[j + 1][i]]],
      ];
    default:
      return grid(_clamp((w / 52).roundToDouble(), 4, 9).toInt(), _clamp((h / 52).roundToDouble(), 3, 6).toInt());
  }
}

List<Patch> _scatter(String effect, double p, Rect window, Rect icon, int seed) {
  final w = window.width, h = window.height, mid = window.center;
  final rng = math.Random(seed);
  final cuts = _cut(effect, w, h, rng);
  final n = cuts.length;
  // Each piece's middle, from the window's.
  final from = [
    for (final c in cuts)
      () {
        final xs = c.map((o) => o.dx), ys = c.map((o) => o.dy);
        return Offset((xs.reduce(math.min) + xs.reduce(math.max) - w) / 2, (ys.reduce(math.min) + ys.reduce(math.max) - h) / 2);
      }(),
  ];
  final far = from.map((d) => (icon.center - mid - d).distance).reduce(math.max);
  return [
    for (final (i, corners) in cuts.indexed)
      () {
        final d = from[i];
        final a = rng.nextDouble(), b = rng.nextDouble(), c = rng.nextDouble();
        late final _V Function(_V) turn;
        late final _V moved;
        late final double alpha;
        switch (effect) {
          case 'blinds':
            final e = _wait(p, i / (n - 1), .9);
            turn = (v) => _rotX(v, _rad(-92 * e));
            moved = (x: 0, y: 0, z: -60 * e);
            alpha = 1 - _pow(e, 5);
          case 'slices':
            final e = _wait(p, (i - (n - 1) / 2).abs() / (n / 2), .45);
            turn = (v) => v;
            moved = (x: 0, y: (i.isOdd ? 1 : -1) * e * e * h * 1.05, z: 0);
            alpha = 1 - e * e;
          case 'shatter':
            final t = math.max(0.0, p - .1 * Offset(d.dx / w, d.dy / h).distance), k = .6 + a * .9;
            turn = (v) => _rotAxis(v, (x: a - .5, y: b - .5, z: (c - .5) * .6), _rad(t * (260 + b * 300)));
            moved = (x: d.dx * t * 1.9 * k + (b - .5) * 160 * t, y: d.dy * t * 1.1 * k - 150 * t * k + 760 * t * t, z: (c - .25) * 520 * t);
            alpha = _clamp((1 - p) * 3, 0, 1);
          case 'swirl':
            final e = _wait(p, 1 - d.distance / Offset(w, h).distance * 2, .5), angle = e * e * 5.2;
            final s = math.sin(angle), co = math.cos(angle), k = math.max(.02, 1 - e * .9);
            turn = (v) => _rotZ((x: v.x * k, y: v.y * k, z: 0), angle);
            moved = (x: (d.dx * co - d.dy * s) * (1 - e) - d.dx, y: (d.dx * s + d.dy * co) * (1 - e) - d.dy, z: 0);
            alpha = 1 - _pow(e, 4);
          default: // stream
            final to = icon.center - mid - d;
            final e = _wait(p, _clamp(to.distance / far, 0, 1), 1.1), f = math.sin(e * math.pi), k = _lerp(1, .14, e);
            turn = (v) => _rotZ((x: v.x * k, y: v.y * k, z: 0), _rad(f * (c - .5) * 150));
            moved = (x: to.dx * e + f * (a - .5) * 150, y: to.dy * math.pow(e, 1.5) + f * (b - .5) * 50, z: 0);
            alpha = 1 - _pow(e, 8);
        }
        final dst = [
          for (final corner in corners)
            () {
              final v = turn((x: corner.dx - w / 2 - d.dx, y: corner.dy - h / 2 - d.dy, z: 0));
              return _seen((x: d.dx + moved.x + v.x, y: d.dy + moved.y + v.y, z: moved.z + v.z), mid, 1100);
            }(),
        ];
        return Patch(corners, dst, alpha);
      }(),
  ];
}
