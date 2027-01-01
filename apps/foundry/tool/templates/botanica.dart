// Botanica: large leaves cut from paper.
import 'dart:math' as math;

import 'common.dart';
import 'leaf_picture.dart';

const _veins = 'M0 20V-380M0 -90L-50 -150M0 -90L50 -150M0 -170L-55 -235M0 -170L55 -235M0 -250L-45 -305M0 -250L45 -305';
const _left = 'M0 0C-90 -120 -90 -300 0 -420C90 -300 90 -120 0 0Z', _right = 'M0 0C90 -120 90 -300 0 -420Z';

Presentation botanica() {
  const blush = '#f7d9d6', deep = '#0f4a3c', moss = '#3c6b5e', white = '#ffffff';
  const green = '#1b6b50', darkGreen = '#145a43', rose = '#e88f86', darkRose = '#d9766e';
  final t = Theme('Botanica', blush, deep, moss, const [green, rose, '#f2b25d', '#2f8a63', '#7cc49d', darkRose], serif, jakarta);
  theme = t;

  /// A leaf standing at [x], [y], turned by [degrees].
  List<Shape> leaf(double x, double y, double degrees, double s, String c, String c2) {
    final a = degrees * math.pi / 180;
    P put(P q) => p(x + (q.x * math.cos(a) - q.y * math.sin(a)) * s, y + (q.x * math.sin(a) + q.y * math.cos(a)) * s);
    List<Sub> at(String d) => [for (final part in svg(d)) part.moved(put)];
    return [
      curves(at(_left), c),
      curves(at(_right), c2),
      if (s > .3) curves(at(_veins), null, line: blush, lw: 3 * s, lineAlpha: .55),
    ];
  }

  List<Shape> bunch(double x, double y, [double s = 1]) => [
        ...leaf(x, y, -70, s, '#2f8a63', '#25744f'),
        ...leaf(x, y, -35, 1.25 * s, green, darkGreen),
        ...leaf(x, y, 0, 1.1 * s, rose, darkRose),
        ...leaf(x, y, 38, 1.3 * s, '#2f8a63', '#25744f'),
        ...leaf(x, y, 72, .95 * s, '#f2b25d', '#e29c40'),
      ];

  // The same leaf in pixels, for the chart's columns.
  final pictures = [
    for (var i = 0; i < 6; i++)
      () {
        // As wide as its number too, as the design's leaves are.
        P put(P q) => p(80 + q.x / 67.5 * 80 * values[i] / 96, q.y / 420 * 500 + 500);
        List<P> shape(String d) => [for (final part in svg(d)) ...part.moved(put).flat()];
        final vein = [
          for (final part in svg(_veins))
            () {
              final a = put(part.start), b = put(part.segments.last.last);
              final along = b - a;
              final side = p(-along.y, along.x) * (2 / along.magnitude);
              return ([a + side, b + side, b - side, a - side], blush, .55);
            }(),
        ];
        return picture(160, 500, [(shape(_left), i.isOdd ? rose : green, 1), (shape(_right), i.isOdd ? darkRose : darkGreen, 1), ...vein]);
      }(),
  ];

  const heading = Style(80, deep, font: '+mj');
  const head = Style(38, white, bold: true), sub = Style(25, '#bcd8cd');
  final title = Place.at('title', 0, 100, 150, 1400, 1, [heading]);

  return Presentation(
    t,
    title: heading,
    body: const Style(30, moss),
    background: blush,
    layouts: [
      layout(cover, under: bunch(1180, 900, 1.45), places: [
        Place.at('ctrTitle', 0, 100, 300, 800, 2, [const Style(128, deep, font: '+mj')]),
        Place.at('subTitle', 1, 106, 520, 760, 1, [const Style(34, moss)]),
      ]),
      layout(pointsLayout, background: deep, under: [
        ...bunch(1560, 960),
        for (var i = 0; i < 3; i++) ...leaf(135, 356.0 + i * 160, 0, .17, [rose, '#f2b25d', '#7cc49d'][i], [darkRose, '#e29c40', '#5fae85'][i]),
      ], places: [
        Place.at('title', 0, 100, 170, 1400, 1, [const Style(84, blush, font: '+mj')]),
        for (var i = 0; i < 3; i++) point(i + 1, 190, 330 + i * 160, 900, head, sub),
      ]),
      layout(chartLayout, background: white, places: [title, Place('chart', 1, 92, 163, 1410, 697, [sub])]),
      layout(twoColumns, under: [...leaf(1560, 960, -30, 1.1, '#2f8a63', '#25744f'), ...leaf(1610, 820, -65, .8, '#f2b25d', '#e29c40')], places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 100 + i * 700.0, 300, 620, 5, [const Style(38, deep, bold: true), const Style(28, moss)], befores: [0, 22], height: 420),
      ]),
      layout(statement, under: [
        ...leaf(60, 960, 20, 1.5, green, darkGreen),
        ...leaf(0, 700, 60, 1, rose, darkRose),
        ...leaf(1540, 960, -20, 1.5, '#2f8a63', '#25744f'),
        ...leaf(1620, 680, -60, 1, '#f2b25d', '#e29c40'),
      ], places: [
        Place.at('title', 0, 800, 380, 1200, 2, [const Style(88, deep, font: '+mj', align: 'ctr')]),
        Place.at('body', 1, 800, 570, 900, 1, [const Style(28, moss, align: 'ctr')]),
      ]),
      layout(titleOnly, under: leaf(1540, 960, -30, 1, green, darkGreen), places: [title]),
      layout(blank),
      layout(pictureLayout, under: [rect(830, 210, 690, 560, green, r: 30, alpha: .14), ...leaf(1530, 900, -35, .8, rose, darkRose)], places: [
        title,
        Place('pic', 1, 850, 230, 650, 520, [sub]),
        Place.at('body', 2, 100, 320, 640, 6, [const Style(34, moss)], height: 420),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('Gather\nround')],
        1: [Para('A table for the whole street')],
      }),
      Slide(pointsLayout, words: {0: const [Para('The evening')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('What people brought')]},
          chart: columns(210 - 235 / 2 + 235 * (1 - 175 / 235) / 2, 223, 1410, 567, [
            Series('Dishes', values, green, labels: const Style(30, deep, bold: true), pictures: pictures),
          ],
              axis: null, bar: 175 / 235, alt: altOf('Dishes brought at each of six evenings'))
            ..labelFormat = '0" dishes"'),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('Nobody leaves\nhungry.')],
        1: [Para('House rule, since always')],
      }),
    ],
  );
}
