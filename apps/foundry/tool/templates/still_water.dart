// Still Water: glass panels over a calm lake at dusk.
import 'common.dart';

Presentation stillWater() {
  const dusk = '#3a3f74', white = '#ffffff', pale = '#dfe2ff', sun = '#ffe2c9', coral = '#f0a08c', lilac = '#a9b4ff';
  final t = Theme('Still Water', dusk, white, pale, const [lilac, coral, '#8fd9ae', '#7f8ef5', sun, '#b98aa0'], jakarta, jakarta);
  theme = t;
  const glass = Grad(white, white, fromAlpha: .27, toAlpha: .08);

  List<Shape> pane(double x, double y, double w, double h) => [
        rect(x, y, w, h, '#2d3160', r: 30, alpha: .55),
        rect(x, y, w, h, glass, r: 30, line: white, lw: 2, lineAlpha: .4),
      ];

  const heading = Style(60, white, font: '+mj', bold: true);
  const head = Style(38, white, bold: true), sub = Style(25, pale);
  Place title(double baseline) => Place.at('title', 0, 170, baseline, 1260, 1, [heading]);

  return Presentation(
    t,
    title: heading,
    body: const Style(30, pale),
    background: const Grad(dusk, '#b98aa0'),
    master: [
      circle(1180, 300, 90, sun, alpha: .9),
      path('M0 430C260 330 420 400 640 360S1100 300 1600 400V520H0Z', '#4b4a7c'),
      path('M0 470C300 420 620 470 900 440S1400 430 1600 460V520H0Z', '#35386a'),
      rect(0, 500, 1600, 400, const Grad('#5a5f97', '#2b3160')),
      for (var i = 0; i < 9; i++) rect(1180 - (60 + i * 16), 530 + i * 36, 120 + i * 32, 5, sun, r: 2.5, alpha: .75 - i * .07),
    ],
    layouts: [
      layout(cover, under: pane(100, 230, 860, 440), places: [
        Place.at('ctrTitle', 0, 160, 400, 760, 2, [const Style(104, white, font: '+mj', bold: true)]),
        Place.at('subTitle', 1, 164, 600, 760, 1, [const Style(32, pale)]),
      ]),
      layout(pointsLayout, under: [
        ...pane(100, 80, 1400, 740),
        for (var i = 0; i < 3; i++) rect(170, 308 + i * 150, 62, 62, ['#7f8ef5', coral, '#8fd9ae'][i], r: 18),
      ], places: [
        title(200),
        for (var i = 0; i < 3; i++) point(i + 1, 260, 350 + i * 150, 1180, head, sub),
      ]),
      layout(chartLayout, under: pane(100, 80, 1400, 740), places: [title(190), Place('chart', 1, 170, 200, 1270, 590, [sub])]),
      layout(twoColumns, under: pane(100, 80, 1400, 740), places: [
        title(190),
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 170 + i * 660.0, 320, 600, 5, [head, const Style(28, pale)], befores: [0, 22], height: 420),
      ]),
      layout(statement, under: pane(260, 230, 1080, 420), places: [
        Place.at('title', 0, 800, 400, 1000, 2, [const Style(64, white, font: '+mj', bold: true, align: 'ctr')]),
        Place.at('body', 1, 800, 570, 1000, 1, [const Style(28, pale, align: 'ctr')]),
      ]),
      layout(titleOnly, under: pane(100, 80, 1400, 130), places: [title(170)]),
      layout(blank),
      layout(pictureLayout, under: [...pane(100, 80, 1400, 740), rect(810, 250, 630, 500, white, r: 24, alpha: .12)], places: [
        title(190),
        Place('pic', 1, 830, 270, 590, 460, [sub]),
        Place.at('body', 2, 170, 330, 580, 6, [const Style(32, pale)], height: 420),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('Calm by\ndefault')],
        1: [Para('What changed in this release')],
      }),
      Slide(pointsLayout, words: {0: const [Para('In short')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('Hours saved each week')]},
          chart: columns(190, 270, 1240, 440, [
            Series('Hours', values, lilac, points: const {5: coral}, labels: const Style(26, white, bold: true)),
          ], axis: const Style(22, white, align: 'ctr'), alt: altOf('Hours saved each week by quarter'))),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('The quietest screen\nin the room.')],
        1: [Para('First impression, day one')],
      }),
    ],
  );
}
