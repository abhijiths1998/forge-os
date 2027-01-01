// What the ten designs share: the order of the layouts, the sample data and
// the small helpers they are written with.
import 'dart:math' as math;

import 'ooxml.dart';

export 'ooxml.dart';

const jakarta = 'Plus Jakarta Sans', grotesk = 'Space Grotesk', serif = 'DM Serif Display', anton = 'Anton', mono = 'JetBrains Mono', fredoka = 'Fredoka';

const values = [38, 52, 47, 68, 81, 96];
const quarters = ['Q1', 'Q2', 'Q3', 'Q4', 'Q5', 'Q6'];
const points = [
  ('Start with the problem', 'One sentence everyone in the room agrees with'),
  ('Show what changes', 'The before and the after, side by side'),
  ('Ask for one thing', 'A decision, a date or a name'),
];

/// The layouts, in every template.
const cover = 0, pointsLayout = 1, chartLayout = 2, twoColumns = 3, statement = 4, titleOnly = 5, blank = 6, pictureLayout = 7;
const layoutNames = ['Cover', 'Title and points', 'Chart', 'Two columns', 'Statement', 'Title only', 'Blank', 'Picture and text'];
const layoutTypes = ['title', 'obj', 'chart', 'twoObj', 'secHead', 'titleOnly', 'blank', 'picTx'];

/// The design's own scatter of stars: the same each time it is written.
double chance(int i, double k) {
  final v = math.sin(i * k + k) * 43758.5453;
  return v - v.floor();
}

Layout layout(int which, {List<Place> places = const [], List<Shape> under = const [], List<Shape> over = const [], Object? background, bool master = true}) =>
    Layout(layoutNames[which], layoutTypes[which], places: places, under: under, over: over, background: background, master: master);

/// A heading and the line under it, [gap] units lower, in one place.
Place point(int idx, double x, double baseline, double w, Style head, Style sub, [double gap = 46]) {
  final natural = head.size * head.line - rise(head.face) * head.size + rise(sub.face) * sub.size;
  return Place.at('body', idx, x, baseline, w, 2, [head, sub],
      befores: [0, gap - natural], height: gap + head.size + sub.size * .6);
}

List<Para> pair(String head, String sub) => [Para(head), Para(sub, level: 1)];

/// The three points of the sample, typed into places 1 to 3.
Map<int, List<Para>> threePoints() => {for (final (i, (a, b)) in points.indexed) i + 1: pair(a, b)};

const twoColumnWords = {
  0: [Para('Before and after')],
  1: [Para('Today'), Para('Three lists, kept by three people', level: 1), Para('Answers arrive by Friday', level: 1)],
  2: [Para('After the change'), Para('One list that everyone can see', level: 1), Para('Answers arrive the same day', level: 1)],
};

const pictureWords = {
  0: [Para('Show the real thing')],
  2: [Para('One picture of it in use says more than a list of what it can do.')],
};

/// A design's columns: [w] wide from [x], [h] high for 100, the first bar
/// standing at [x] itself.
Chart columns(double x, double y, double w, double h, List<Series> series,
    {required Style? axis, String alt = '', int gap = 61, int overlap = 0, double max = 100, List<String> categories = quarters, double bar = .62}) {
  final slot = w / categories.length;
  final left = x - slot * (1 - bar) / 2;
  const above = 60.0, below = 70.0;
  return Chart('column', left, y - above, w, h + above + below, [0, above, w, h], series,
      categories: categories, axis: axis, gap: gap, overlap: overlap, max: max, alt: alt);
}

String altOf(String what, [List<num> data = values, List<String> of = quarters]) =>
    'Chart: $what. ${[for (var i = 0; i < data.length; i++) '${of[i]} ${data[i]}'].join(', ')}.';

/// Shapes of ink on [paper]: each, and where two or three cover each other
/// the colour multiplying them gives, drawn as shapes of its own. Every shape
/// must be convex.
List<Shape> inks(List<(Sub, String)> shapes, {String? paper}) {
  String on(String ink) => paper == null ? ink : multiply(paper, ink);
  final flat = [for (final (s, _) in shapes) s.flat()];
  return [
    for (final (s, c) in shapes) curves([s], on(c)),
    for (var i = 0; i < shapes.length; i++)
      for (var j = i + 1; j < shapes.length; j++)
        if (overlap(flat[i], flat[j]) case final both when both.length > 2) polygon(both, on(multiply(shapes[i].$2, shapes[j].$2))),
    for (var i = 0; i < shapes.length; i++)
      for (var j = i + 1; j < shapes.length; j++)
        for (var k = j + 1; k < shapes.length; k++)
          if (overlap(overlap(flat[i], flat[j]), flat[k]) case final all when all.length > 2) polygon(all, on(multiply(multiply(shapes[i].$2, shapes[j].$2), shapes[k].$2))),
  ];
}

Sub box(num x, num y, num w, num h) => svg('M$x ${y}h${w}v${h}h${-w}Z').single;
