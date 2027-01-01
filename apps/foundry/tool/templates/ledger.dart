// Ledger: black, white and one field of mint.
import 'common.dart';

Presentation ledger() {
  const mint = '#a9f0c6', black = '#0b0b0b', white = '#ffffff';
  final t = Theme('Ledger', white, black, black, const [black, mint, '#5cc793', '#8a8a8a', '#2f8a63', '#c9c9c9'], grotesk, grotesk);
  theme = t;

  const heading = Style(64, black, font: '+mj', bold: true, spacing: -2);
  final title = Place.at('title', 0, 70, 150, 1460, 1, [heading]);

  // A card of the points slide: a number and what it counts.
  Place card(int i, String number, String words) {
    final big = Style(96, number, bold: true, spacing: -3);
    final small = Style(34, words);
    return point(i + 1, 105 + i * 500.0, 360, 400, big, small, 260);
  }

  return Presentation(
    t,
    title: heading,
    body: const Style(30, black),
    background: white,
    layouts: [
      layout(cover, under: [
        rect(0, 0, 900, 900, mint),
        for (var i = 0; i < 6; i++) rect(980 + i * 95, 780 - values[i] * 6.2, 70, values[i] * 6.2, black),
      ], places: [
        Place.at('ctrTitle', 0, 70, 330, 800, 2, [const Style(128, black, font: '+mj', bold: true, spacing: -5)]),
        Place.at('subTitle', 1, 76, 820, 700, 1, [const Style(32, black)]),
      ]),
      layout(pointsLayout, under: [
        for (var i = 0; i < 3; i++) rect(70 + i * 500, 240, 460, 560, [mint, '#f1f1f1', black][i]),
      ], places: [
        title,
        card(0, black, black),
        card(1, black, black),
        card(2, mint, white),
      ]),
      layout(chartLayout, under: [rect(70, 219, 1460, 2, black)], places: [title, Place('chart', 1, 110, 220, 1420, 590, [heading])]),
      layout(twoColumns, under: [rect(70, 230, 700, 560, mint), rect(830, 230, 700, 560, '#f1f1f1')], places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 110 + i * 760.0, 330, 620, 5, [const Style(46, black, bold: true), const Style(30, black)], befores: [0, 24], height: 420),
      ]),
      layout(statement, background: black, places: [
        Place.at('title', 0, 70, 470, 1460, 1, [const Style(300, mint, font: '+mj', bold: true, spacing: -14)]),
        Place.at('body', 1, 84, 600, 1300, 2, [const Style(48, white)]),
      ]),
      layout(titleOnly, under: [rect(70, 219, 1460, 2, black)], places: [title]),
      layout(blank),
      layout(pictureLayout, under: [rect(900, 0, 700, 900, mint)], places: [
        Place.at('title', 0, 70, 200, 780, 2, [const Style(84, black, font: '+mj', bold: true, spacing: -3)]),
        Place('pic', 1, 960, 60, 580, 780, [heading]),
        Place.at('body', 2, 70, 500, 740, 5, [const Style(36, black)], height: 320),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('Annual\nresults')],
        1: [Para('Board copy')],
      }, extra: [words(1520, 820, '2026', const Style(28, black, bold: true, align: 'r'), w: 200)]),
      Slide(pointsLayout, words: {
        0: const [Para('Three things to decide')],
        1: pair('4.2', 'Million to invest\nthis year'),
        2: pair('31', 'People to hire\nby autumn'),
        3: pair('Q3', 'Is when we open\nthe second site'),
      }),
      Slide(chartLayout,
          words: const {0: [Para('Income up in four of the last five quarters')]},
          chart: columns(110, 280, 1420, 460, [
            Series('Income', values, black, points: const {5: mint}, labels: const Style(26, black, bold: true)),
          ], axis: const Style(22, black, align: 'ctr'), alt: altOf('Income by quarter'))),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('+153%')],
        1: [Para('Income against the first quarter.\nThe plan said ninety.')],
      }),
    ],
  );
}
