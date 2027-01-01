// Blueprint: drafting lines on cobalt.
import 'common.dart';

Presentation blueprint() {
  const cobalt = '#1b46c2', white = '#ffffff', faint = '#cfdcff';
  final t = Theme('Blueprint', cobalt, white, faint, const ['#8fb0ff', '#ffd23f', '#7fe3d0', '#ff9d7a', '#c9a7ff', '#b5e48c'], mono, mono);
  theme = t;

  // The grid: every fourth line heavier.
  Shape grid(bool heavy) {
    final d = StringBuffer();
    for (var i = 0; i < 33; i++) {
      if ((i % 4 == 0) == heavy) d.write('M${i * 50} 0V900');
    }
    for (var i = 0; i < 19; i++) {
      if ((i % 4 == 0) == heavy) d.write('M0 ${i * 50}H1600');
    }
    return stroke('$d', white, heavy ? 1.4 : .6, .28);
  }

  const heading = Style(60, white, font: '+mj', bold: true);
  const head = Style(36, white, bold: true), sub = Style(25, faint);
  final title = Place.at('title', 0, 100, 150, 1400, 1, [heading]);

  return Presentation(
    t,
    title: heading,
    body: const Style(30, faint),
    background: cobalt,
    master: [grid(false), grid(true)],
    layouts: [
      layout(cover, under: [
        stroke('M1000 300h400v360h-400zM1000 300l100 -110h400l-100 110M1400 660l100 -110v-360M1060 360h280v240h-280z', white, 4),
        circle(1200, 480, 78, null, line: white, lw: 4),
        circle(1200, 480, 30, null, line: white, lw: 4),
        stroke('M1080 480h240M1200 380v200', white, 1.5, 1, const [14, 8]),
        stroke('M1000 725H1400M1000 711v28M1400 711v28', white, 2),
        rect(1140, 707, 120, 36, cobalt),
        words(1200, 733, '400', const Style(24, white, align: 'ctr'), w: 120, decoration: true),
      ], places: [
        Place.at('ctrTitle', 0, 100, 330, 860, 2, [const Style(100, white, font: '+mj', bold: true)]),
        Place.at('subTitle', 1, 104, 530, 880, 1, [const Style(30, faint)]),
      ]),
      layout(pointsLayout, under: [
        for (var i = 0; i < 3; i++) ...[
          rect(100, 258 + i * 170, 84, 84, cobalt, line: white),
          words(142, 316 + i * 170, 'ABC'[i], const Style(38, white, bold: true, align: 'ctr'), w: 80, decoration: true),
          if (i < 2) stroke('M142 ${342 + i * 170}v86', white, 2, 1, const [8, 7]),
        ],
      ], places: [
        Place.at('title', 0, 100, 160, 1400, 1, [heading]),
        for (var i = 0; i < 3; i++) point(i + 1, 230, 310 + i * 170, 1260, head, sub),
      ]),
      layout(chartLayout, over: [stroke('M110 760H1500', white, 3)], places: [title, Place('chart', 1, 107.5, 160, 1350, 670, [sub])]),
      layout(twoColumns, under: [stroke('M800 250V760', white, 2, 1, const [14, 8])], places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 100 + i * 760.0, 300, 640, 5, [head, const Style(26, faint)], befores: [0, 24], height: 460),
      ]),
      layout(statement, under: [
        rect(200, 220, 1200, 440, cobalt, line: white, lw: 4),
        rect(216, 236, 1168, 408, null, line: white, lw: 1.5),
      ], places: [
        Place.at('title', 0, 800, 390, 1140, 2, [const Style(56, white, font: '+mj', bold: true, align: 'ctr')]),
        Place.at('body', 1, 800, 580, 1100, 1, [const Style(26, faint, align: 'ctr')]),
      ]),
      layout(titleOnly, over: [stroke('M100 200H1500M100 188v24M1500 188v24', white, 2)], places: [title]),
      layout(blank),
      layout(pictureLayout, under: [
        rect(800, 220, 700, 540, cobalt, line: white, lw: 4),
        stroke('M800 220L1500 760M1500 220L800 760', white, 1.5, .6, const [14, 8]),
      ], places: [
        title,
        Place('pic', 1, 816, 236, 668, 508, [sub]),
        Place.at('body', 2, 100, 320, 620, 6, [const Style(32, faint)], height: 420),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('How it is\nbuilt')],
        1: [Para('Assembly overview, sheet 1 of 4')],
      }),
      Slide(pointsLayout, words: {0: const [Para('Order of work')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('Load by test run')]},
          chart: columns(150, 220, 1350, 540, [
            Series('Load', values, null, line: white, points: const {5: white}, labels: const Style(28, white, bold: true)),
          ],
              axis: const Style(24, faint, align: 'ctr'),
              bar: 140 / 225,
              categories: const ['Run 1', 'Run 2', 'Run 3', 'Run 4', 'Run 5', 'Run 6'],
              alt: altOf('Load in kilonewtons by test run', values, const ['Run 1', 'Run 2', 'Run 3', 'Run 4', 'Run 5', 'Run 6']))
            ..labelFormat = '0" kN"'),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('Measure twice.\nThen ask who measured.')],
        1: [Para('Workshop wall')],
      }),
    ],
  );
}
