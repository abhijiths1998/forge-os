// Aurora: ribbons of light on a deep night sky.
import 'common.dart';

Presentation aurora() {
  const deep = '#07122e', white = '#ffffff', soft = '#b9cfe6', mint = '#c9f5ea';
  final t = Theme('Aurora', deep, white, soft, const ['#37e6b0', '#2a6cf0', '#9a6bff', '#37e6d0', '#ff7ac6', '#7a5cff'], jakarta, jakarta);
  const a1 = Grad.across('#37e6b0', '#2a6cf0'), a2 = Grad.across('#9a6bff', '#37e6d0'), a3 = Grad.across('#ff7ac6', '#7a5cff');
  theme = t;

  List<Shape> ribbons(double y, [double k = 1]) => [
        path('M0 ${y + 180}C300 ${y - 120 * k} 560 ${y + 330 * k} 900 ${y + 60}S1400 ${y - 160 * k} 1600 ${y + 40}V${y + 150}C1380 ${y - 20} 1180 ${y + 210} 900 ${y + 190}S320 ${y + 40} 0 ${y + 330}Z', a1, alpha: .8),
        path('M0 ${y + 300}C340 ${y + 40} 620 ${y + 420 * k} 980 ${y + 170}S1440 $y 1600 ${y + 170}V${y + 230}C1420 ${y + 90} 1200 ${y + 300} 980 ${y + 250}S360 ${y + 200} 0 ${y + 390}Z', a2, alpha: .75),
        path('M0 ${y + 90}C400 ${y - 60} 700 ${y + 220} 1100 ${y + 20}S1500 ${y - 60} 1600 ${y - 40}V${y}C1500 ${y - 10} 1300 ${y + 60} 1100 ${y + 80}S420 ${y + 30} 0 ${y + 150}Z', a3, alpha: .7),
      ];

  const heading = Style(64, white, font: '+mj', bold: true);
  const head = Style(38, white, bold: true), sub = Style(25, soft);
  final title = Place.at('title', 0, 110, 160, 1380, 1, [heading]);
  const axis = Style(22, '#e8fbff', align: 'ctr');

  return Presentation(
    t,
    title: heading,
    body: const Style(30, soft),
    background: const Grad(deep, '#123a4a'),
    master: [for (var i = 0; i < 40; i++) circle(chance(i, 12.99) * 1600, chance(i, 78.23) * 420, 1.0 + i % 3, white, alpha: .3 + i % 5 / 8)],
    layouts: [
      layout(cover, under: ribbons(430), places: [
        Place.at('ctrTitle', 0, 110, 250, 1200, 2, [const Style(112, white, font: '+mj', bold: true)]),
        Place.at('subTitle', 1, 114, 470, 1000, 1, [const Style(34, mint)]),
      ]),
      layout(pointsLayout, under: [
        ...ribbons(700, .4),
        for (var i = 0; i < 3; i++) ...[
          circle(150, 304 + i * 140, 34, [a1, a2, a3][i]),
          words(150, 316 + i * 140, '${i + 1}', const Style(32, deep, bold: true, align: 'ctr'), w: 68, decoration: true),
        ],
      ], places: [
        title,
        for (var i = 0; i < 3; i++) point(i + 1, 220, 310 + i * 140, 1260, head, sub),
      ]),
      layout(chartLayout, places: [title, Place('chart', 1, 109, 190, 1300, 630, [sub])]),
      layout(twoColumns, under: ribbons(700, .4), places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 110 + i * 720.0, 300, 660, 5, [head, const Style(28, soft)], befores: [0, 22], height: 420),
      ]),
      layout(statement, under: [...ribbons(250), rect(200, 260, 1200, 380, deep, r: 28, alpha: .82)], places: [
        Place.at('title', 0, 800, 420, 1160, 2, [const Style(60, white, font: '+mj', bold: true, align: 'ctr')]),
        Place.at('body', 1, 800, 580, 1160, 1, [const Style(28, '#9ff0d8', align: 'ctr')]),
      ]),
      layout(titleOnly, under: ribbons(700, .4), places: [title]),
      layout(blank),
      layout(pictureLayout, under: [
        rect(810, 240, 700, 540, '#37e6d0', r: 28, alpha: .16),
      ], places: [
        Place.at('title', 0, 110, 160, 1380, 1, [heading]),
        Place('pic', 1, 830, 260, 660, 500, [sub]),
        Place.at('body', 2, 110, 330, 620, 5, [const Style(34, soft)], height: 400),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('A brighter way\nto launch')],
        1: [Para('Product story, spring season')],
      }),
      Slide(pointsLayout, words: {0: const [Para('Three steps')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('Sign-ups keep climbing')]},
          chart: columns(150, 250, 1300, 500, [
            Series('Sign-ups', values, a1, points: const {5: a3}, labels: const Style(26, '#e8fbff', bold: true)),
          ], axis: axis, alt: altOf('Sign-ups by quarter'))),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('The best demo is the one\npeople finish themselves.')],
        1: [Para('A note from the test group')],
      }),
    ],
  );
}
