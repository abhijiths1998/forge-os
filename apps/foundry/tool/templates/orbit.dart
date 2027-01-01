// Orbit: planets, rings and a lot of dark.
import 'dart:math' as math;

import 'common.dart';

Presentation orbit() {
  const space = '#0a0d1f', white = '#ffffff', mist = '#b7bce6', sand = '#ffe2b8';
  final t = Theme('Orbit', space, white, mist, const ['#ffcf8a', '#8fe3ff', '#e3c4ff', '#e0603f', '#2b57d6', '#7a3fd1'], grotesk, grotesk);
  theme = t;
  const o1 = Grad.across('#ffcf8a', '#e0603f'), o2 = Grad.across('#8fe3ff', '#2b57d6'), o3 = Grad.across('#e3c4ff', '#7a3fd1');
  const planets = [o1, o2, o3];

  /// A planet and the shade on its far side.
  List<Shape> planet(double x, double y, double r, Grad fill) => [
        circle(x, y, r, fill),
        path('M$x ${y - r}A$r $r 0 0 1 $x ${y + r}A${r * 1.25} ${r * 1.25} 0 0 0 $x ${y - r}Z', '#05071a', alpha: .45),
      ];

  // The ring lies 18 degrees off level.
  Sub tilted(Sub s, double x, double y) {
    const a = -18 * math.pi / 180;
    return s.moved((q) => p(x + (q.x - x) * math.cos(a) - (q.y - y) * math.sin(a), y + (q.x - x) * math.sin(a) + (q.y - y) * math.cos(a)));
  }

  const heading = Style(64, white, font: '+mj', bold: true);
  const head = Style(42, white, bold: true), sub = Style(25, mist);
  final title = Place.at('title', 0, 100, 150, 1400, 1, [heading]);
  const years = ['2021', '2022', '2023', '2024', '2025', '2026'];

  return Presentation(
    t,
    title: heading,
    body: const Style(30, mist),
    background: const Grad(space, '#1a1440'),
    master: [for (var i = 0; i < 70; i++) circle(chance(i, 12.99) * 1600, chance(i, 78.23) * 900, 1 + i % 3 * .8, white, alpha: .25 + i % 6 / 9)],
    layouts: [
      layout(cover, under: [
        curves([tilted(ellipseSub(1150, 470, 470, 110), 1150, 470)], null, line: sand, lw: 16, lineAlpha: .85),
        ...planet(1150, 470, 270, o1),
        curves([tilted(svg('M680 470A470 110 0 0 0 1620 470').single, 1150, 470)], null, line: sand, lw: 16),
        ...planet(1460, 150, 48, o2),
      ], places: [
        Place.at('ctrTitle', 0, 100, 330, 900, 2, [const Style(120, white, font: '+mj', bold: true)]),
        Place.at('subTitle', 1, 106, 540, 800, 1, [const Style(34, '#c3c8f2')]),
      ]),
      layout(pointsLayout, under: [
        for (var i = 0; i < 3; i++) ...planet(170, 330.0 + i * 170, 46, planets[i]),
        ...planet(1620, 860, 300, o3),
      ], places: [
        Place.at('title', 0, 100, 160, 1400, 1, [const Style(70, white, font: '+mj', bold: true)]),
        for (var i = 0; i < 3; i++) point(i + 1, 270, 330 + i * 170, 1000, head, sub),
      ]),
      layout(chartLayout, under: [stroke('M100 700Q800 560 1560 700'.replaceFirst('Q800 560', 'C567 607 1067 607'), white, 2, .3)], places: [
        title,
        Place('chart', 1, 80, 0, 1440, 760, [sub]),
      ]),
      layout(twoColumns, under: planet(1620, 860, 220, o3), places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 100 + i * 720.0, 300, 640, 5, [head, const Style(28, mist)], befores: [0, 22], height: 420),
      ]),
      layout(statement, under: planet(800, 1250, 640, o2), places: [
        Place.at('title', 0, 800, 290, 1300, 2, [const Style(72, white, font: '+mj', bold: true, align: 'ctr')]),
        Place.at('body', 1, 800, 480, 1200, 1, [const Style(28, '#c3c8f2', align: 'ctr')]),
      ]),
      layout(titleOnly, under: planet(1460, 150, 48, o2), places: [Place.at('title', 0, 100, 150, 1250, 1, [heading])]),
      layout(blank),
      layout(pictureLayout, under: [rect(820, 240, 700, 540, '#8fe3ff', r: 30, alpha: .14), ...planet(1510, 240, 70, o1)], places: [
        title,
        Place('pic', 1, 840, 260, 660, 500, [sub]),
        Place.at('body', 2, 100, 320, 620, 6, [const Style(34, mist)], height: 420),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('What is\nout there?')],
        1: [Para('An evening with the observatory')],
      }),
      Slide(pointsLayout, words: {0: const [Para('Three open questions')], ...threePoints()}),
      // A planet a year, as high and as large as the number found. The plot
      // has 3 units a world, 0 at y 700.
      Slide(chartLayout,
          words: const {0: [Para('Worlds found each year')]},
          chart: Chart('bubble', 80, 0, 1440, 760, [0, 0, 1440, 760], [
            Series('Worlds', values, o1, sizes: values, points: const {1: o2, 2: o3, 4: o2, 5: o3}, labels: const Style(40, white, bold: true, align: 'ctr'), position: 'ctr'),
          ], across: const [1, 2, 3, 4, 5, 6], xMin: .5, xMax: 6.5, min: -20, yMax: 233.3, alt: altOf('Worlds found each year', values, years)),
          extra: [for (var i = 0; i < 6; i++) words(200 + i * 240, 805, years[i], const Style(24, mist, align: 'ctr'), w: 120)]),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('Every map begins with\nan empty corner.')],
        1: [Para('Opening words, star party')],
      }),
    ],
  );
}
