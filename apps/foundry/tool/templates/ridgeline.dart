// Ridgeline: layered mountains at first light.
import 'common.dart';

Presentation ridgeline() {
  const paper = '#fff3e4', plum = '#43245a', wine = '#7a3d5e', cream = '#fff4dc';
  final t = Theme('Ridgeline', paper, plum, wine, const ['#d4747a', '#8a4274', '#e88a7d', '#a8527a', '#ffb38a', '#5c2f66'], serif, jakarta);
  theme = t;
  const dawn = Grad('#ffb38a', '#ffe3c2');
  const r1 = Grad('#e88a7d', '#d4747a'), r2 = Grad('#a8527a', '#8a4274'), r3 = Grad('#5c2f66', plum), r4 = Grad('#2a1a45', '#1c1233');

  List<Shape> mountains([double y = 0]) => [
        path('M0 ${560 + y}L180 ${430 + y} 330 ${520 + y} 560 ${330 + y} 760 ${500 + y} 960 ${390 + y} 1180 ${540 + y} 1400 ${400 + y} 1600 ${500 + y}V900H0Z', r1),
        path('M0 ${640 + y}L240 ${520 + y} 420 ${640 + y} 700 ${470 + y} 940 ${650 + y} 1200 ${500 + y} 1420 ${640 + y} 1600 ${560 + y}V900H0Z', r2),
        path('M0 ${740 + y}L300 ${620 + y} 560 ${750 + y} 820 ${610 + y} 1100 ${760 + y} 1360 ${640 + y} 1600 ${740 + y}V900H0Z', r3),
        path('M0 ${830 + y}C300 ${740 + y} 520 ${850 + y} 820 ${790 + y}S1400 ${840 + y} 1600 ${780 + y}V900H0Z', r4),
      ];

  const heading = Style(72, plum, font: '+mj');
  const head = Style(38, plum, bold: true), sub = Style(25, wine);
  final title = Place.at('title', 0, 100, 160, 1400, 1, [heading]);

  // Each day is a mountain of its own: a series that is nothing but at its
  // peak, half way between two days' starts.
  final days = [for (var i = 0; i < 13; i++) i.isOdd ? 'Day ${i ~/ 2 + 1}' : ' '];
  final peaks = [
    for (var i = 0; i < 6; i++)
      Series('Day ${i + 1}', [for (var k = 0; k < 13; k++) k == 2 * i + 1 ? values[i] * 10 : 0], [r1, r2, r3][i % 3],
          alpha: .92),
    Series('Top', [for (var k = 0; k < 13; k++) k.isOdd ? values[k ~/ 2] * 10 : null], null, over: true, labels: const Style(30, plum, bold: true, align: 'ctr')),
  ];

  return Presentation(
    t,
    title: heading,
    body: const Style(30, wine),
    background: dawn,
    layouts: [
      layout(cover, under: [circle(1130, 330, 120, cream), ...mountains()], places: [
        Place.at('ctrTitle', 0, 100, 200, 1300, 1, [const Style(118, plum, font: '+mj')]),
        Place.at('subTitle', 1, 106, 270, 900, 1, [const Style(34, wine)]),
      ]),
      layout(pointsLayout, under: [
        ...mountains(330),
        for (var i = 0; i < 3; i++) path('M100 ${310 + i * 140}l30 -48 30 48z', ['#d4747a', '#8a4274', plum][i]),
      ], places: [
        title,
        for (var i = 0; i < 3; i++) point(i + 1, 190, 300 + i * 140, 1300, head, sub),
      ]),
      layout(chartLayout, background: paper, places: [Place.at('title', 0, 100, 150, 1400, 1, [heading]), Place('chart', 1, 90, 190, 1440, 680, [sub])]),
      layout(twoColumns, under: mountains(330), places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 100 + i * 730.0, 300, 670, 5, [head, const Style(28, wine)], befores: [0, 22], height: 400),
      ]),
      layout(statement, background: r3, under: [
        circle(800, 360, 330, '#ffb38a', alpha: .13),
        circle(800, 360, 230, '#ffb38a', alpha: .13),
        ...mountains(150),
      ], places: [
        Place.at('title', 0, 800, 330, 1300, 2, [const Style(76, cream, font: '+mj', align: 'ctr')]),
        Place.at('body', 1, 800, 490, 1200, 1, [const Style(28, '#ffd9bd', align: 'ctr')]),
      ]),
      layout(titleOnly, under: mountains(330), places: [title]),
      layout(blank),
      layout(pictureLayout, under: [rect(820, 230, 700, 520, '#8a4274', r: 24, alpha: .18), ...mountains(330)], places: [
        title,
        Place('pic', 1, 840, 250, 660, 480, [sub]),
        Place.at('body', 2, 100, 320, 640, 5, [const Style(34, wine)], height: 300),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('The long way up')],
        1: [Para('Seven days on the northern ridge')],
      }),
      Slide(pointsLayout, words: {0: const [Para('Before we leave')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('Height gained each day')]},
          chart: Chart('area', 90, 190, 1440, 680, [0, 60, 1440, 540], peaks,
              categories: days, max: 1000, axis: const Style(24, wine, align: 'ctr'), labelFormat: '0" m"',
              alt: altOf('Metres gained each day', [for (final v in values) v * 10], [for (var i = 1; i <= 6; i++) 'Day $i']))),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('Nobody remembers\nthe easy part.')],
        1: [Para('Summit book, page 41')],
      }),
    ],
  );
}
