// Writes a presentation (.pptx) from shapes given on the design's 1600 x 900
// plane: one unit is 7620 EMU, and a font size of z units is 0.6 z points.
// Only what the slide templates (tool/templates.dart) need.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:foundry/doc/zip.dart';

int emu(num u) => (u * 7620).round();

/// Points times a hundred, of a size in units.
int pt(num u) => (u * 60).round();

String esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

// ------------------------------------------------------------------ colours

/// The theme of one template. As Foundry's own themes (lib/doc/themes.dart):
/// dk1 is the text's colour and lt1 the page's, on a dark page too.
class Theme {
  const Theme(this.name, this.background, this.title, this.body, this.accents, this.major, this.minor);
  final String name, background, title, body, major, minor;
  final List<String> accents;

  /// dk1 lt1 dk2 lt2 accent1..6 hlink folHlink
  List<String> get scheme => [body, background, title, background, ...accents, accents[0], accents[4]];

  /// The scheme's own name for [hex], so that another theme changes it too.
  String? slot(String hex) {
    if (hex == title) return 'tx2';
    if (hex == body) return 'tx1';
    if (hex == background) return 'bg1';
    final i = accents.indexOf(hex);
    return i < 0 ? null : 'accent${i + 1}';
  }
}

/// The theme colours are looked up in, set while a template is written.
late Theme theme;

/// Set while a chart's fills are written: LibreOffice saves a chart's fill
/// given as the theme's text or page colour as no fill at all, so only the
/// accents go by name there.
bool _chartFill = false;

/// `#rrggbb`, with [alpha] of one.
String colour(String hex, [double alpha = 1]) {
  final h = hex.toLowerCase();
  final a = alpha >= 1 ? '' : '<a:alpha val="${(alpha * 100000).round()}"/>';
  var slot = theme.slot(h);
  if (_chartFill && !(slot?.startsWith('accent') ?? false)) slot = null;
  return slot != null ? '<a:schemeClr val="$slot">$a</a:schemeClr>' : '<a:srgbClr val="${h.substring(1).toUpperCase()}">$a</a:srgbClr>';
}

/// A linear gradient. [angle] in degrees: 90 runs top to bottom.
class Grad {
  const Grad(this.from, this.to, {this.angle = 90, this.fromAlpha = 1, this.toAlpha = 1});
  final String from, to;
  final double angle, fromAlpha, toAlpha;

  /// As the design's G(id, a, b) along the width: a little downwards.
  const Grad.across(this.from, this.to)
      : angle = 14,
        fromAlpha = 1,
        toAlpha = 1;
}

/// Two colours side by side with a hard edge [at] of the way across: where
/// one ink lies over another, and where it does not.
class Split {
  const Split(this.left, this.right, this.at);
  final String left, right;
  final double at;
}

/// A fill: a colour, a [Grad], a [Split], or null for none.
String fillXml(Object? fill, [double alpha = 1]) {
  if (fill == null) return '<a:noFill/>';
  if (fill is Grad) {
    return '<a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0">${colour(fill.from, alpha * fill.fromAlpha)}</a:gs><a:gs pos="100000">${colour(fill.to, alpha * fill.toAlpha)}</a:gs></a:gsLst>'
        '<a:lin ang="${(fill.angle * 60000).round()}" scaled="1"/></a:gradFill>';
  }
  if (fill is Split) {
    final stops = [(0.0, fill.left), (fill.at, fill.left), (fill.at, fill.right), (1.0, fill.right)];
    return '<a:gradFill rotWithShape="1"><a:gsLst>${[for (final (at, c) in stops) '<a:gs pos="${(at * 100000).round()}">${colour(c, alpha)}</a:gs>'].join()}</a:gsLst><a:lin ang="0" scaled="1"/></a:gradFill>';
  }
  return '<a:solidFill>${colour(fill as String, alpha)}</a:solidFill>';
}

String lineXml(String? line, [double width = 3, double alpha = 1, List<double>? dash]) {
  if (line == null) return '<a:ln><a:noFill/></a:ln>';
  final d = dash == null ? '' : '<a:custDash><a:ds d="${(dash[0] / width * 100000).round()}" sp="${(dash[1] / width * 100000).round()}"/></a:custDash>';
  return '<a:ln w="${emu(width)}"><a:solidFill>${colour(line, alpha)}</a:solidFill>$d</a:ln>';
}

/// Two inks on top of each other (the design's multiply).
String multiply(String a, String b) {
  int channel(String c, int i) => int.parse(c.substring(1 + i * 2, 3 + i * 2), radix: 16);
  return '#${[for (var i = 0; i < 3; i++) (channel(a, i) * channel(b, i) / 255).round().toRadixString(16).padLeft(2, '0')].join()}';
}

// ------------------------------------------------------------------- paths

typedef P = math.Point<double>;

P p(num x, num y) => P(x.toDouble(), y.toDouble());

/// One part of a path: a start, then lines (one point) and curves (three).
class Sub {
  Sub(this.start);
  final P start;
  final segments = <List<P>>[];
  bool closed = false;

  Sub moved(P Function(P) f) {
    final s = Sub(f(start))..closed = closed;
    s.segments.addAll([for (final seg in segments) seg.map(f).toList()]);
    return s;
  }

  /// Every point on it, curves in small steps.
  List<P> flat() {
    final out = [start];
    for (final s in segments) {
      if (s.length == 1) {
        out.add(s[0]);
      } else {
        final a = out.last;
        for (var i = 1; i <= 24; i++) {
          final t = i / 24, u = 1 - t;
          out.add(a * (u * u * u) + s[0] * (3 * u * u * t) + s[1] * (3 * u * t * t) + s[2] * (t * t * t));
        }
      }
    }
    return out;
  }
}

/// An SVG path's `d`: M L H V C S A Z, in either case.
List<Sub> svg(String d) {
  final tokens = RegExp(r'[a-zA-Z]|-?\d*\.?\d+').allMatches(d).map((m) => m[0]!).toList();
  final subs = <Sub>[];
  var at = p(0, 0);
  P? control;
  var i = 0;
  var command = '';
  double next() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    if (RegExp('[a-zA-Z]').hasMatch(tokens[i])) command = tokens[i++];
    final relative = command == command.toLowerCase();
    P read() {
      final q = p(next(), next());
      return relative ? at + q : q;
    }

    void line(P to) {
      subs.last.segments.add([to]);
      at = to;
      control = null;
    }

    switch (command.toUpperCase()) {
      case 'M':
        at = read();
        subs.add(Sub(at));
        control = null;
        command = relative ? 'l' : 'L';
      case 'L':
        line(read());
      case 'H':
        final x = next();
        line(p(relative ? at.x + x : x, at.y));
      case 'V':
        final y = next();
        line(p(at.x, relative ? at.y + y : y));
      case 'C':
      case 'S':
        final one = command.toUpperCase() == 'C' ? read() : (control == null ? at : at * 2 - control!);
        final two = read(), to = read();
        subs.last.segments.add([one, two, to]);
        control = two;
        at = to;
      case 'A':
        final rx = next(), ry = next();
        next(); // rotation: none of the design's arcs has one
        final large = next() != 0, sweep = next() != 0;
        final to = read();
        subs.last.segments.addAll(_arc(at, to, rx, ry, large, sweep));
        at = to;
        control = null;
      case 'Z':
        subs.last.closed = true;
        at = subs.last.start;
        control = null;
      default:
        throw FormatException('path command $command');
    }
  }
  return subs;
}

/// An elliptical arc as curves (the SVG rules for the centre).
List<List<P>> _arc(P a, P b, double rx, double ry, bool large, bool sweep) {
  final x = (a.x - b.x) / 2, y = (a.y - b.y) / 2;
  final over = x * x / (rx * rx) + y * y / (ry * ry);
  if (over > 1) {
    rx *= math.sqrt(over);
    ry *= math.sqrt(over);
  }
  final top = rx * rx * ry * ry - rx * rx * y * y - ry * ry * x * x;
  final k = math.sqrt(math.max(0, top / (rx * rx * y * y + ry * ry * x * x))) * (large == sweep ? -1 : 1);
  final cx = k * rx * y / ry + (a.x + b.x) / 2, cy = -k * ry * x / rx + (a.y + b.y) / 2;
  final from = math.atan2((a.y - cy) / ry, (a.x - cx) / rx);
  var turn = math.atan2((b.y - cy) / ry, (b.x - cx) / rx) - from;
  if (sweep && turn < 0) turn += 2 * math.pi;
  if (!sweep && turn > 0) turn -= 2 * math.pi;
  return arcCurves(cx, cy, rx, ry, from, turn);
}

List<List<P>> arcCurves(double cx, double cy, double rx, double ry, double from, double turn) {
  final n = math.max(1, (turn.abs() / (math.pi / 2)).ceil());
  final step = turn / n, k = 4 / 3 * math.tan(step / 4);
  return [
    for (var i = 0; i < n; i++)
      () {
        final s = from + step * i, e = s + step;
        return [
          p(cx + rx * (math.cos(s) - k * math.sin(s)), cy + ry * (math.sin(s) + k * math.cos(s))),
          p(cx + rx * (math.cos(e) + k * math.sin(e)), cy + ry * (math.sin(e) - k * math.cos(e))),
          p(cx + rx * math.cos(e), cy + ry * math.sin(e)),
        ];
      }(),
  ];
}

Sub ellipseSub(num cx, num cy, num rx, num ry) {
  final s = Sub(p(cx + rx, cy))..closed = true;
  s.segments.addAll(arcCurves(cx.toDouble(), cy.toDouble(), rx.toDouble(), ry.toDouble(), 0, 2 * math.pi));
  return s;
}

/// Where two convex shapes cover each other.
List<P> overlap(List<P> shape, List<P> by) {
  var out = shape;
  var area = 0.0;
  for (var i = 0; i < by.length; i++) {
    final a = by[i], b = by[(i + 1) % by.length];
    area += a.x * b.y - b.x * a.y;
  }
  for (var i = 0; i < by.length && out.isNotEmpty; i++) {
    final a = by[i], b = by[(i + 1) % by.length];
    double side(P q) => ((b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x)) * (area < 0 ? -1 : 1);
    final from = out;
    out = [];
    for (var k = 0; k < from.length; k++) {
      final c = from[k], d = from[(k + 1) % from.length];
      final sc = side(c), sd = side(d);
      if (sc >= 0) out.add(c);
      if ((sc >= 0) != (sd >= 0)) out.add(c + (d - c) * (sc / (sc - sd)));
    }
  }
  return out;
}

// ------------------------------------------------------------------ shapes

/// One thing in a shape tree. [ids] gives the numbers, new in each part.
typedef Shape = String Function(int Function() ids);

const _decorative = '<a:extLst><a:ext uri="{C183D7F6-B498-43B3-948B-1728B52AA6E4}">'
    '<adec:decorative xmlns:adec="http://schemas.microsoft.com/office/drawing/2017/decorative" val="1"/></a:ext></a:extLst>';

String _xfrm(num x, num y, num w, num h, [String ns = 'a']) =>
    '<$ns:xfrm><a:off x="${emu(x)}" y="${emu(y)}"/><a:ext cx="${emu(w)}" cy="${emu(h)}"/></$ns:xfrm>';

Shape _sp(String what, String xfrm, String geometry) => (ids) {
      final id = ids();
      return '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="$what $id">$_decorative</p:cNvPr><p:cNvSpPr/><p:nvPr userDrawn="1"/></p:nvSpPr>'
          '<p:spPr>$xfrm$geometry</p:spPr></p:sp>';
    };

Shape rect(num x, num y, num w, num h, Object? fill, {double r = 0, double alpha = 1, String? line, double lw = 3, double lineAlpha = 1}) {
  final geometry = r == 0
      ? '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
      : '<a:prstGeom prst="roundRect"><a:avLst><a:gd name="adj" fmla="val ${(r / math.min(w, h) * 100000).round()}"/></a:avLst></a:prstGeom>';
  return _sp('Box', _xfrm(x, y, w, h), '$geometry${fillXml(fill, alpha)}${lineXml(line, lw, lineAlpha)}');
}

Shape circle(num cx, num cy, num r, Object? fill, {double alpha = 1, String? line, double lw = 3}) => _sp(
    'Circle', _xfrm(cx - r, cy - r, r * 2, r * 2), '<a:prstGeom prst="ellipse"><a:avLst/></a:prstGeom>${fillXml(fill, alpha)}${lineXml(line, lw)}');

/// A shape of paths; its place is the box around them.
Shape curves(List<Sub> subs, Object? fill, {double alpha = 1, String? line, double lw = 3, double lineAlpha = 1, List<double>? dash}) {
  final all = [for (final s in subs) ...s.flat()];
  final left = all.map((q) => q.x).reduce(math.min), top = all.map((q) => q.y).reduce(math.min);
  final w = math.max(1.0, all.map((q) => q.x).reduce(math.max) - left), h = math.max(1.0, all.map((q) => q.y).reduce(math.max) - top);
  String point(P q) => '<a:pt x="${emu(q.x - left)}" y="${emu(q.y - top)}"/>';
  final paths = StringBuffer('<a:path w="${emu(w)}" h="${emu(h)}"${fill == null ? ' fill="none"' : ''}>');
  for (final s in subs) {
    paths.write('<a:moveTo>${point(s.start)}</a:moveTo>');
    for (final seg in s.segments) {
      final tag = seg.length == 1 ? 'lnTo' : 'cubicBezTo';
      paths.write('<a:$tag>${seg.map(point).join()}</a:$tag>');
    }
    if (s.closed) paths.write('<a:close/>');
  }
  paths.write('</a:path>');
  return _sp('Shape', _xfrm(left, top, w, h),
      '<a:custGeom><a:avLst/><a:gdLst/><a:ahLst/><a:cxnLst/><a:rect l="0" t="0" r="r" b="b"/><a:pathLst>$paths</a:pathLst></a:custGeom>'
      '${fillXml(fill, alpha)}${lineXml(line, lw, lineAlpha, dash)}');
}

Shape path(String d, Object? fill, {double alpha = 1, String? line, double lw = 3, double lineAlpha = 1, List<double>? dash}) =>
    curves(svg(d), fill, alpha: alpha, line: line, lw: lw, lineAlpha: lineAlpha, dash: dash);

/// A stroke with no fill.
Shape stroke(String d, String line, [double lw = 3, double alpha = 1, List<double>? dash]) =>
    path(d, null, line: line, lw: lw, lineAlpha: alpha, dash: dash);

Shape polygon(List<P> points, Object? fill, {double alpha = 1}) {
  final s = Sub(points.first)..closed = true;
  s.segments.addAll([for (final q in points.skip(1)) [q]]);
  return curves([s], fill, alpha: alpha);
}

// -------------------------------------------------------------------- text

/// How far under a line's top its words stand, in sizes, when lines are 1.1
/// sizes apart: 1.1 less the font's descent.
double rise(String face) => 1.1 -
    switch (face) {
      'Anton' => .205,
      'DM Serif Display' => .22,
      'Fredoka' => .21,
      'JetBrains Mono' => .20,
      'Space Grotesk' => .20,
      _ => .222,
    };

/// A kind of text: size in units, colour, '+mj' or '+mn' or a font's name.
class Style {
  const Style(this.size, this.color, {this.font = '+mn', this.bold = false, this.spacing = 0, this.align = 'l', this.line = 1.1});
  final double size, spacing, line;
  final String color, font, align;
  final bool bold;

  String get face => switch (font) { '+mj' => theme.major, '+mn' => theme.minor, _ => font };
  String get _latin => '<a:latin typeface="${font.startsWith('+') ? '$font-lt' : esc(font)}"/>';

  /// The attributes and children of a run's properties.
  String run(String tag) => '<a:$tag lang="en-GB" sz="${pt(size)}" b="${bold ? 1 : 0}" spc="${pt(spacing)}" dirty="0">'
      '<a:solidFill>${colour(color)}</a:solidFill>$_latin</a:$tag>';

  /// A level's look in a list style. [before] in units.
  String level(int n, [double before = 0]) => '<a:lvl${n}pPr marL="0" indent="0" algn="$align">'
      '<a:lnSpc><a:spcPts val="${pt(size * line)}"/></a:lnSpc><a:spcBef><a:spcPts val="${pt(before)}"/></a:spcBef><a:buNone/>'
      '${run('defRPr')}</a:lvl${n}pPr>';
}

/// A paragraph: '\n' in its words breaks the line. [style] only where the
/// place's own does not do (a sample's colour).
class Para {
  const Para(this.text, {this.level = 0, this.style});
  final String text;
  final int level;
  final Style? style;

  String get xml {
    final r = style?.run('rPr') ?? '<a:rPr lang="en-GB" dirty="0"/>';
    return '<a:p>${level == 0 ? '' : '<a:pPr lvl="$level"/>'}${text.split('\n').map((l) => '<a:r>$r<a:t>${esc(l)}</a:t></a:r>').join('<a:br>$r</a:br>')}</a:p>';
  }
}

String _body(String anchor) => '<a:bodyPr wrap="square" lIns="0" tIns="0" rIns="0" bIns="0" anchor="$anchor"><a:noAutofit/></a:bodyPr>';

/// A text placeholder of a layout (or the master).
class Place {
  Place(this.type, this.idx, this.x, this.y, this.w, this.h, this.styles, {this.anchor = 't', this.befores = const []});

  /// 'ctrTitle', 'title', 'subTitle', 'body', 'pic' or 'chart'.
  final String type;
  final int idx;
  final double x, y, w, h;
  final List<Style> styles;
  final List<double> befores;
  final String anchor;

  /// A place whose first line stands on [baseline]: as the design's words do.
  static Place at(String type, int idx, double x, double baseline, double w, int lines, List<Style> styles,
      {List<double> befores = const [], double? height}) {
    final s = styles.first;
    final left = switch (s.align) { 'ctr' => x - w / 2, 'r' => x - w, _ => x };
    return Place(type, idx, left, baseline - rise(s.face) * s.size, w, height ?? s.size * s.line * lines + s.size * .2, styles,
        befores: befores);
  }

  String get name => switch (type) {
        'title' || 'ctrTitle' => 'Title',
        'subTitle' => 'Subtitle',
        'pic' => 'Picture',
        'chart' => 'Chart',
        _ => 'Text',
      };

  String get ph => '<p:ph${type == 'obj' ? '' : ' type="$type"'}${idx == 0 ? '' : ' idx="$idx"'}/>';

  Shape get shape => (ids) {
        final id = ids();
        final levels = [for (final (i, s) in styles.indexed) s.level(i + 1, i < befores.length ? befores[i] : 0)].join();
        return '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="$name $id"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr>$ph</p:nvPr></p:nvSpPr>'
            '<p:spPr>${_xfrm(x, y, w, h)}</p:spPr><p:txBody>${_body(anchor)}<a:lstStyle>$levels</a:lstStyle>'
            '<a:p><a:endParaRPr lang="en-GB"/></a:p></p:txBody></p:sp>';
      };

  /// A sample's paragraph, with its colour written on it where that is not
  /// one of the theme's: LibreOffice, saving, gives such words the master's
  /// theme colour instead of the layout's own.
  Para _coloured(Para p) {
    final s = styles[math.min(p.level, styles.length - 1)];
    return p.style != null || theme.slot(s.color) != null ? p : Para(p.text, level: p.level, style: s);
  }

  /// This place on a slide, with its words.
  Shape filled(List<Para> words) => (ids) {
        final id = ids();
        final text = type == 'pic' || type == 'chart' ? '' : '<p:txBody><a:bodyPr/><a:lstStyle/>${words.map((w) => _coloured(w).xml).join()}</p:txBody>';
        return '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="$name $id"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr>$ph</p:nvPr></p:nvSpPr><p:spPr/>$text</p:sp>';
      };
}

/// Words that are no placeholder: labels of the decoration, and a sample's
/// small lines (which are the person's to change, so not decorative).
Shape words(double x, double baseline, String text, Style s, {double? w, bool decoration = false}) => (ids) {
      final lines = text.split('\n').length;
      final width = w ?? 600;
      final left = switch (s.align) { 'ctr' => x - width / 2, 'r' => x - width, _ => x };
      final id = ids();
      final paragraph = '<a:p><a:pPr algn="${s.align}"><a:lnSpc><a:spcPts val="${pt(s.size * s.line)}"/></a:lnSpc><a:buNone/></a:pPr>'
          '${text.split('\n').map((l) => '<a:r>${s.run('rPr')}<a:t>${esc(l)}</a:t></a:r>').join('<a:br/>')}</a:p>';
      return '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="Text $id">${decoration ? _decorative : ''}</p:cNvPr><p:cNvSpPr txBox="1"/><p:nvPr${decoration ? ' userDrawn="1"' : ''}/></p:nvSpPr>'
          '<p:spPr>${_xfrm(left, baseline - rise(s.face) * s.size, width, s.size * s.line * lines + s.size * .2)}<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>'
          '<p:txBody>${_body('t')}<a:lstStyle/>$paragraph</p:txBody></p:sp>';
    };

// ------------------------------------------------------------------ charts

class Series {
  Series(this.name, this.values, this.fill, {this.points = const {}, this.line, this.lw = 3, this.alpha = 1, this.labels, this.labelAt, this.labelPoints, this.position = 'outEnd', this.sizes, this.pictures, this.over = false});

  /// An area chart's numbers: a line that is not seen, each cell the largest of
  /// its row, so that they stand above the areas and follow them.
  final bool over;
  final String name;
  /// Null is an empty cell.
  final List<num?> values;
  final Object? fill;

  /// Points filled differently.
  final Map<int, Object?> points;
  final String? line;
  final double lw, alpha;

  /// The numbers shown on it, and where.
  final Style? labels, labelAt;
  final Set<int>? labelPoints;
  final String position;

  /// A bubble chart's sizes; [values] are then the heights.
  final List<num>? sizes;

  /// A PNG drawn in each column instead of a colour.
  final List<Uint8List>? pictures;
}

class Chart {
  Chart(this.kind, this.x, this.y, this.w, this.h, this.plot, this.series,
      {this.categories = const [], this.across, this.axis, this.min = 0, this.max = 100, this.gap = 61, this.overlap = 0, this.numberFormat = 'General', this.alt = '', this.xMin, this.xMax, this.yMax, this.xFormat, this.sizeBy = 'area', this.bubbleScale = 100, this.labelFormat = 'General'});

  /// 'column', 'bar' (one full bar), 'area' or 'bubble'.
  final String kind;

  /// The frame, and the plot inside it (left, top, width, height), in units.
  final double x, y, w, h;
  final List<double> plot;
  final List<Series> series;
  final List<String> categories;

  /// A bubble chart's places along the width.
  final List<num>? across;

  /// The words under the plot.
  final Style? axis;
  final double min, max;
  final int gap, overlap, bubbleScale;
  final String numberFormat, alt, sizeBy;
  String labelFormat;
  final double? xMin, xMax, yMax;
  final String? xFormat;

  /// Filled in when the presentation is written.
  int number = 0;

  Shape frame(Place? place) => (ids) {
        final id = ids();
        return '<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="$id" name="Chart $id" descr="${esc(alt)}"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr>'
            '<p:nvPr>${place?.ph ?? ''}</p:nvPr></p:nvGraphicFramePr>${_xfrm(x, y, w, h, 'p')}<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/chart">'
            '<c:chart xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" r:id="chart$number"/></a:graphicData></a:graphic></p:graphicFrame>';
      };

  static String _col(int i) => String.fromCharCode(65 + i);

  /// The sheet behind it: rows of words and numbers.
  List<List<Object?>> get cells => kind == 'bubble'
      ? [
          ['Along', for (final s in series) ...[s.name, '${s.name} size']],
          for (var i = 0; i < across!.length; i++) [across![i], for (final s in series) ...[s.values[i], s.sizes![i]]],
        ]
      : [
          ['', for (final s in series) s.name],
          for (var i = 0; i < categories.length; i++) [categories[i], for (final s in series) s.values[i]],
        ];

  String _cache(Iterable<Object?> values, String ref, {bool words = false}) {
    final points = [for (final (i, v) in values.indexed) if (v != null) '<c:pt idx="$i"><c:v>${esc('$v')}</c:v></c:pt>'].join();
    return words
        ? '<c:strRef><c:f>$ref</c:f><c:strCache><c:ptCount val="${values.length}"/>$points</c:strCache></c:strRef>'
        : '<c:numRef><c:f>$ref</c:f><c:numCache><c:formatCode>General</c:formatCode><c:ptCount val="${values.length}"/>$points</c:numCache></c:numRef>';
  }

  static String _text(Style s) => '<c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr>${s.run('defRPr')}</a:pPr><a:endParaRPr lang="en-GB"/></a:p></c:txPr>';

  static const _bare = '<c:spPr><a:noFill/><a:ln><a:noFill/></a:ln></c:spPr>';

  String _labels(Series s) {
    if (s.labels == null) return '';
    String flags(bool on) => '<c:showLegendKey val="0"/><c:showVal val="${on ? 1 : 0}"/><c:showCatName val="0"/><c:showSerName val="0"/><c:showPercent val="0"/><c:showBubbleSize val="0"/>';
    final look = '<c:numFmt formatCode="${esc(labelFormat)}" sourceLinked="0"/>$_bare${_text(s.labels!)}${kind == 'area' && !s.over ? '' : '<c:dLblPos val="${s.over ? 't' : s.position}"/>'}';
    final one = s.labelPoints;
    if (one != null) {
      return '<c:dLbls>${[for (final i in one) '<c:dLbl><c:idx val="$i"/>$look${flags(true)}</c:dLbl>'].join()}${flags(false)}</c:dLbls>';
    }
    return '<c:dLbls>$look${flags(true)}</c:dLbls>';
  }

  String _point(Object? fill, Series s, [int? picture]) {
    _chartFill = true;
    final body = picture != null
        ? '<a:blipFill><a:blip r:embed="pic$picture"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>'
        : fillXml(fill, s.alpha);
    final out = '<c:spPr>$body${lineXml(s.line, s.lw)}</c:spPr>';
    _chartFill = false;
    return out;
  }

  String get xml {
    final out = StringBuffer();
    var column = 1;
    final line = StringBuffer();
    for (final (n, s) in series.indexed) {
      final last = (kind == 'bubble' ? across!.length : categories.length) + 1;
      String ref(int c) => 'Sheet1!\$${_col(c)}\$2:\$${_col(c)}\$$last';
      if (s.over) {
        line.write('<c:ser><c:idx val="$n"/><c:order val="$n"/><c:tx>${_cache([s.name], 'Sheet1!\$${_col(column)}\$1', words: true)}</c:tx>'
            '<c:spPr><a:ln><a:noFill/></a:ln></c:spPr><c:marker><c:symbol val="none"/></c:marker>${_labels(s)}'
            '<c:cat>${_cache(categories, ref(0), words: true)}</c:cat><c:val>${_cache(s.values, ref(column))}</c:val><c:smooth val="0"/></c:ser>');
        column += 1;
        continue;
      }
      out.write('<c:ser><c:idx val="$n"/><c:order val="$n"/><c:tx>${_cache([s.name], 'Sheet1!\$${_col(column)}\$1', words: true)}</c:tx>');
      out.write(_point(s.fill, s, s.pictures == null ? null : 0));
      if (kind == 'column' || kind == 'bar' || kind == 'bubble') out.write('<c:invertIfNegative val="0"/>');
      final own = s.pictures != null ? {for (var i = 0; i < s.pictures!.length; i++) i: null} : s.points;
      for (final e in own.entries) {
        out.write('<c:dPt><c:idx val="${e.key}"/><c:invertIfNegative val="0"/><c:bubble3D val="0"/>${_point(e.value, s, s.pictures == null ? null : e.key)}</c:dPt>');
      }
      out.write(_labels(s));
      if (kind == 'bubble') {
        out.write('<c:xVal>${_cache(across!, ref(0))}</c:xVal><c:yVal>${_cache(s.values, ref(column))}</c:yVal>'
            '<c:bubbleSize>${_cache(s.sizes!, ref(column + 1))}</c:bubbleSize><c:bubble3D val="0"/>');
        column += 2;
      } else {
        out.write('<c:cat>${_cache(categories, ref(0), words: true)}</c:cat><c:val>${_cache(s.values, ref(column))}</c:val>');
        column += 1;
      }
      out.write('</c:ser>');
    }
    const ids = '<c:axId val="1001"/><c:axId val="1002"/>';
    final chart = switch (kind) {
      'bubble' => '<c:bubbleChart><c:varyColors val="0"/>$out<c:bubbleScale val="$bubbleScale"/><c:showNegBubbles val="0"/><c:sizeRepresents val="$sizeBy"/>$ids</c:bubbleChart>',
      'area' => '<c:areaChart><c:grouping val="standard"/><c:varyColors val="0"/>$out$ids</c:areaChart>'
          '${line.isEmpty ? '' : '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>$line<c:marker val="1"/>$ids</c:lineChart>'}',
      'bar' => '<c:barChart><c:barDir val="bar"/><c:grouping val="percentStacked"/><c:varyColors val="0"/>$out<c:gapWidth val="0"/><c:overlap val="100"/>$ids</c:barChart>',
      _ => '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/><c:varyColors val="0"/>$out<c:gapWidth val="$gap"/><c:overlap val="$overlap"/>$ids</c:barChart>',
    };
    String axisXml(String tag, int id, int other, String at, {double? low, double? high, bool shown = false, String? format, String extra = ''}) =>
        '<c:$tag><c:axId val="$id"/><c:scaling><c:orientation val="minMax"/>${high == null ? '' : '<c:max val="$high"/>'}${low == null ? '' : '<c:min val="$low"/>'}</c:scaling>'
        '<c:delete val="${shown ? 0 : 1}"/><c:axPos val="$at"/>${format == null ? '' : '<c:numFmt formatCode="${esc(format)}" sourceLinked="0"/>'}'
        '<c:majorTickMark val="none"/><c:minorTickMark val="none"/><c:tickLblPos val="${shown ? 'nextTo' : 'none'}"/>$_bare${shown && axis != null ? _text(axis!) : ''}<c:crossAx val="$other"/>$extra</c:$tag>';
    final axes = kind == 'bubble'
        ? '${axisXml('valAx', 1001, 1002, 'b', low: xMin, high: xMax, shown: axis != null, format: xFormat, extra: '<c:crosses val="autoZero"/><c:crossBetween val="midCat"/><c:majorUnit val="1"/>')}'
            '${axisXml('valAx', 1002, 1001, 'l', low: min, high: yMax, extra: '<c:crosses val="autoZero"/><c:crossBetween val="midCat"/>')}'
        : '${axisXml('catAx', 1001, 1002, 'b', shown: axis != null, extra: '<c:crosses val="autoZero"/><c:auto val="1"/><c:lblAlgn val="ctr"/><c:lblOffset val="100"/><c:tickLblSkip val="1"/><c:noMultiLvlLbl val="0"/>')}'
            '${axisXml('valAx', 1002, 1001, 'l', low: kind == 'bar' ? null : min, high: kind == 'bar' ? null : max, extra: '<c:crosses val="autoZero"/><c:crossBetween val="${kind == 'area' ? 'midCat' : 'between'}"/>')}';
    final f = [plot[0] / w, plot[1] / h, plot[2] / w, plot[3] / h];
    return '$_head<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" xmlns:a="$_a" xmlns:r="$_r">'
        '<c:roundedCorners val="0"/><c:chart><c:autoTitleDeleted val="1"/><c:plotArea><c:layout><c:manualLayout><c:layoutTarget val="inner"/><c:xMode val="edge"/><c:yMode val="edge"/>'
        '<c:x val="${f[0]}"/><c:y val="${f[1]}"/><c:w val="${f[2]}"/><c:h val="${f[3]}"/></c:manualLayout></c:layout>'
        '$chart$axes$_bare</c:plotArea><c:plotVisOnly val="1"/><c:dispBlanksAs val="gap"/></c:chart>$_bare'
        '${_text(axis ?? const Style(24, '#000000'))}'
        '<c:externalData r:id="sheet"><c:autoUpdate val="0"/></c:externalData></c:chartSpace>';
  }

  /// The workbook "Edit data" opens.
  Uint8List get workbook {
    final over = series.indexWhere((s) => s.over);
    final rows = [
      for (final (r, row) in cells.indexed)
        '<row r="${r + 1}">${[
          for (final (c, v) in row.indexed)
            if (v == null) '' else
            if (over >= 0 && r > 0 && c == over + 1) '<c r="${_col(c)}${r + 1}"><f>MAX(B${r + 1}:${_col(c - 1)}${r + 1})</f><v>$v</v></c>' else
            v is num ? '<c r="${_col(c)}${r + 1}"><v>$v</v></c>' : '<c r="${_col(c)}${r + 1}" t="inlineStr"><is><t>${esc('$v')}</t></is></c>',
        ].join()}</row>',
    ].join();
    const main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    final zip = Zip();
    void put(String name, String xml) => zip.put(name, utf8.encode('$_head$xml'));
    put('[Content_Types].xml',
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="$_ct.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="$_ct.spreadsheetml.worksheet+xml"/></Types>');
    put('_rels/.rels', _rels([('rId1', 'officeDocument', 'xl/workbook.xml')]));
    put('xl/workbook.xml', '<workbook xmlns="$main" xmlns:r="$_r"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>');
    put('xl/_rels/workbook.xml.rels', _rels([('rId1', 'worksheet', 'worksheets/sheet1.xml')]));
    put('xl/worksheets/sheet1.xml', '<worksheet xmlns="$main"><sheetData>$rows</sheetData></worksheet>');
    return zip.bytes();
  }
}

// ------------------------------------------------------------ presentation

class Layout {
  Layout(this.name, this.type, {this.places = const [], this.under = const [], this.over = const [], this.background, this.master = true});
  final String name, type;
  final List<Place> places;

  /// Decoration behind the placeholders, and in front of them.
  final List<Shape> under, over;
  final Object? background;

  /// Whether the master's decoration shows.
  final bool master;
}

class Slide {
  Slide(this.layout, {this.words = const {}, this.extra = const [], this.chart});

  /// Which layout, by its place in the list.
  final int layout;

  /// What is typed into each placeholder, by idx (the title is 0).
  final Map<int, List<Para>> words;
  final List<Shape> extra;
  final Chart? chart;
}

class Presentation {
  Presentation(this.theme, {required this.background, this.master = const [], required this.layouts, required this.slides, required this.title, required this.body});
  final Theme theme;
  final Object background;
  final List<Shape> master;
  final List<Layout> layouts;
  final List<Slide> slides;

  /// The master's own title and text, which the layouts change.
  final Style title, body;
}

const _head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const _r = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const _ct = 'application/vnd.openxmlformats-officedocument';
const _ns = 'xmlns:a="$_a" xmlns:r="$_r" xmlns:p="$_p"';

String _rels(List<(String, String, String)> list) => '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '${[for (final (id, type, target) in list) '<Relationship Id="$id" Type="${type == 'package' ? '$_r/package' : type == 'core' ? 'http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties' : '$_r/$type'}" Target="$target"/>'].join()}</Relationships>';

String _tree(List<Shape> shapes) {
  var n = 1;
  int ids() => ++n;
  return '<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>${shapes.map((s) => s(ids)).join()}</p:spTree>';
}

String _background(Object? fill) => fill == null ? '' : '<p:bg><p:bgPr>${fillXml(fill)}<a:effectLst/></p:bgPr></p:bg>';

String _theme(Theme t) {
  const names = ['dk1', 'lt1', 'dk2', 'lt2', 'accent1', 'accent2', 'accent3', 'accent4', 'accent5', 'accent6', 'hlink', 'folHlink'];
  final scheme = [for (final (i, c) in t.scheme.indexed) '<a:${names[i]}><a:srgbClr val="${c.substring(1).toUpperCase()}"/></a:${names[i]}>'].join();
  String font(String tag, String face) => '<a:$tag><a:latin typeface="$face"/><a:ea typeface=""/><a:cs typeface=""/></a:$tag>';
  const fill = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>';
  String line(int w) => '<a:ln w="$w">$fill</a:ln>';
  const effect = '<a:effectStyle><a:effectLst/></a:effectStyle>';
  return '$_head<a:theme xmlns:a="$_a" name="${t.name}"><a:themeElements><a:clrScheme name="${t.name}">$scheme</a:clrScheme>'
      '<a:fontScheme name="${t.name}">${font('majorFont', t.major)}${font('minorFont', t.minor)}</a:fontScheme>'
      '<a:fmtScheme name="${t.name}"><a:fillStyleLst>$fill$fill$fill</a:fillStyleLst><a:lnStyleLst>${line(9525)}${line(19050)}${line(28575)}</a:lnStyleLst>'
      '<a:effectStyleLst>$effect$effect$effect</a:effectStyleLst><a:bgFillStyleLst>$fill$fill$fill</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>';
}

/// The .pptx.
Uint8List write(Presentation deck) {
  theme = deck.theme;
  final zip = Zip();
  void put(String name, String xml) => zip.put(name, utf8.encode(xml));
  final overrides = <String, String>{
    '/ppt/presentation.xml': '$_ct.presentationml.presentation.main+xml',
    '/ppt/presProps.xml': '$_ct.presentationml.presProps+xml',
    '/ppt/viewProps.xml': '$_ct.presentationml.viewProps+xml',
    '/ppt/tableStyles.xml': '$_ct.presentationml.tableStyles+xml',
    '/ppt/theme/theme1.xml': '$_ct.theme+xml',
    '/ppt/slideMasters/slideMaster1.xml': '$_ct.presentationml.slideMaster+xml',
    '/docProps/core.xml': 'application/vnd.openxmlformats-package.core-properties+xml',
    '/docProps/app.xml': '$_ct.extended-properties+xml',
  };

  put('_rels/.rels', '$_head${_rels([('rId1', 'officeDocument', 'ppt/presentation.xml'), ('rId2', 'core', 'docProps/core.xml'), ('rId3', 'extended-properties', 'docProps/app.xml')])}');
  put('docProps/core.xml',
      '$_head<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>${esc(deck.theme.name)}</dc:title></cp:coreProperties>');
  put('docProps/app.xml', '$_head<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>Showpiece</Application></Properties>');
  put('ppt/presentation.xml',
      '$_head<p:presentation $_ns saveSubsetFonts="1"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="master"/></p:sldMasterIdLst>'
      '<p:sldIdLst>${[for (var i = 0; i < deck.slides.length; i++) '<p:sldId id="${256 + i}" r:id="slide${i + 1}"/>'].join()}</p:sldIdLst>'
      '<p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>');
  put('ppt/_rels/presentation.xml.rels', '$_head${_rels([
    ('master', 'slideMaster', 'slideMasters/slideMaster1.xml'),
    for (var i = 0; i < deck.slides.length; i++) ('slide${i + 1}', 'slide', 'slides/slide${i + 1}.xml'),
    ('props', 'presProps', 'presProps.xml'),
    ('view', 'viewProps', 'viewProps.xml'),
    ('tables', 'tableStyles', 'tableStyles.xml'),
    ('theme', 'theme', 'theme/theme1.xml'),
  ])}');
  put('ppt/presProps.xml', '$_head<p:presentationPr $_ns/>');
  put('ppt/viewProps.xml', '$_head<p:viewPr $_ns/>');
  put('ppt/tableStyles.xml', '$_head<a:tblStyleLst xmlns:a="$_a" def="{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}"/>');
  put('ppt/theme/theme1.xml', _theme(deck.theme));

  final w = deck.title, b = deck.body;
  final levels = [for (var i = 1; i <= 5; i++) b.level(i, b.size * .4)].join();
  final masterPlaces = [
    Place('title', 0, 100, 60, 1400, 130, [w]),
    Place('body', 1, 100, 240, 1400, 580, [for (var i = 0; i < 5; i++) b]),
  ];
  put('ppt/slideMasters/slideMaster1.xml',
      '$_head<p:sldMaster $_ns><p:cSld>${_background(deck.background)}${_tree([...deck.master, for (final m in masterPlaces) m.shape])}</p:cSld>'
      '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>'
      '<p:sldLayoutIdLst>${[for (var i = 0; i < deck.layouts.length; i++) '<p:sldLayoutId id="${2147483649 + i}" r:id="layout${i + 1}"/>'].join()}</p:sldLayoutIdLst>'
      '<p:txStyles><p:titleStyle>${w.level(1)}</p:titleStyle><p:bodyStyle>$levels</p:bodyStyle><p:otherStyle>${b.level(1)}</p:otherStyle></p:txStyles></p:sldMaster>');
  put('ppt/slideMasters/_rels/slideMaster1.xml.rels', '$_head${_rels([
    for (var i = 0; i < deck.layouts.length; i++) ('layout${i + 1}', 'slideLayout', '../slideLayouts/slideLayout${i + 1}.xml'),
    ('theme', 'theme', '../theme/theme1.xml'),
  ])}');

  for (final (i, l) in deck.layouts.indexed) {
    final n = i + 1;
    overrides['/ppt/slideLayouts/slideLayout$n.xml'] = '$_ct.presentationml.slideLayout+xml';
    put('ppt/slideLayouts/slideLayout$n.xml',
        '$_head<p:sldLayout $_ns type="${l.type}" preserve="1"${l.master ? '' : ' showMasterSp="0"'}><p:cSld name="${l.name}">${_background(l.background)}'
        '${_tree([...l.under, for (final q in l.places) q.shape, ...l.over])}</p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>');
    put('ppt/slideLayouts/_rels/slideLayout$n.xml.rels', '$_head${_rels([('master', 'slideMaster', '../slideMasters/slideMaster1.xml')])}');
  }

  var charts = 0, media = 0;
  for (final (i, s) in deck.slides.indexed) {
    final n = i + 1, layout = deck.layouts[s.layout];
    final rels = [('layout', 'slideLayout', '../slideLayouts/slideLayout${s.layout + 1}.xml')];
    final chart = s.chart;
    Place? chartPlace;
    if (chart != null) {
      chart.number = ++charts;
      chartPlace = layout.places.where((q) => q.type == 'chart').firstOrNull;
      rels.add(('chart$charts', 'chart', '../charts/chart$charts.xml'));
      overrides['/ppt/charts/chart$charts.xml'] = '$_ct.drawingml.chart+xml';
      put('ppt/charts/chart$charts.xml', chart.xml);
      final chartRels = [('sheet', 'package', '../embeddings/chart$charts.xlsx')];
      for (final ser in chart.series) {
        for (final (k, picture) in (ser.pictures ?? const <Uint8List>[]).indexed) {
          zip.put('ppt/media/image${++media}.png', picture);
          chartRels.add(('pic$k', 'image', '../media/image$media.png'));
        }
      }
      put('ppt/charts/_rels/chart$charts.xml.rels', '$_head${_rels(chartRels)}');
      zip.put('ppt/embeddings/chart$charts.xlsx', chart.workbook);
    }
    final shapes = [
      for (final q in layout.places)
        if (q.type != 'chart' && (q.type == 'pic' || s.words[q.idx] != null)) q.filled(s.words[q.idx] ?? const []),
      if (chart != null) chart.frame(chartPlace),
      ...s.extra,
    ];
    overrides['/ppt/slides/slide$n.xml'] = '$_ct.presentationml.slide+xml';
    put('ppt/slides/slide$n.xml', '$_head<p:sld $_ns><p:cSld>${_tree(shapes)}</p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>');
    put('ppt/slides/_rels/slide$n.xml.rels', '$_head${_rels(rels)}');
  }

  put('[Content_Types].xml',
      '$_head<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="xlsx" ContentType="$_ct.spreadsheetml.sheet"/>'
      '${[for (final e in overrides.entries) '<Override PartName="${e.key}" ContentType="${e.value}"/>'].join()}</Types>');
  return zip.bytes();
}
