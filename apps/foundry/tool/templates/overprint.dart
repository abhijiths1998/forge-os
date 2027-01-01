// Overprint: two inks that mix where they meet.
import 'common.dart';

Presentation overprint() {
  const paper = '#fdfdf8', ink = '#1d2150', soft = '#565a86', pink = '#ff5a8a', blue = '#2b6ef2', yellow = '#ffd23f', white = '#ffffff';
  final t = Theme('Overprint', paper, ink, soft, [pink, blue, yellow, multiply(pink, blue), multiply(pink, yellow), multiply(blue, yellow)], fredoka, fredoka);
  theme = t;

  const heading = Style(84, ink, font: '+mj', bold: true);
  const head = Style(44, ink, bold: true), sub = Style(25, soft);
  final title = Place.at('title', 0, 90, 140, 1180, 1, [heading]);
  List<Shape> band() => inks([(box(0, 0, 1600, 210), yellow), (ellipseSub(1450, 150, 170, 170), pink)]);

  return Presentation(
    t,
    title: heading,
    body: const Style(30, soft),
    background: paper,
    layouts: [
      layout(cover, under: inks([(ellipseSub(1060, 360, 300, 300), pink), (ellipseSub(1300, 560, 270, 270), blue), (box(820, 560, 330, 250), yellow)]), places: [
        Place.at('ctrTitle', 0, 90, 330, 860, 3, [const Style(150, ink, font: '+mj', bold: true)]),
        Place.at('subTitle', 1, 96, 780, 700, 1, [const Style(34, ink)]),
      ]),
      layout(pointsLayout, under: [
        ...band(),
        ...inks([(ellipseSub(150, 350, 52, 52), pink), (ellipseSub(182, 364, 38, 38), blue)]),
        ...inks([(box(100, 484, 92, 92), blue), (ellipseSub(186, 552, 40, 40), yellow)]),
        ...inks([(svg('M96 760L150 660 204 760Z').single, yellow), (ellipseSub(180, 716, 38, 38), pink)]),
      ], places: [
        title,
        for (var i = 0; i < 3; i++) point(i + 1, 240, 350 + i * 180, 1200, head, sub, 50),
      ]),
      layout(chartLayout, over: [stroke('M90 780H1540', ink, 5)], places: [
        Place.at('title', 0, 90, 150, 1400, 1, [heading]),
        Place('chart', 1, 87.5, 160, 1440, 690, [sub]),
      ]),
      layout(twoColumns, under: band(), places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 90 + i * 740.0, 350, 680, 5, [head, const Style(30, soft)], befores: [0, 22], height: 420),
      ]),
      layout(statement, background: pink, under: inks([(ellipseSub(300, 760, 330, 330), yellow), (ellipseSub(1400, 140, 300, 300), blue)], paper: pink), places: [
        Place.at('title', 0, 800, 390, 1300, 2, [const Style(100, white, font: '+mj', bold: true, align: 'ctr')]),
        Place.at('body', 1, 800, 610, 1200, 1, [const Style(34, white, align: 'ctr')]),
      ]),
      layout(titleOnly, under: band(), places: [title]),
      layout(blank),
      layout(pictureLayout, under: inks([(box(860, 260, 660, 520), yellow), (ellipseSub(880, 730, 110, 110), blue)]), places: [
        title,
        Place('pic', 1, 830, 230, 660, 520, [sub]),
        Place.at('body', 2, 90, 330, 640, 5, [const Style(36, soft)], height: 400),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('Make\nsomething\nodd')],
        1: [Para('Ideas evening')],
      }),
      Slide(pointsLayout, words: {0: const [Para('House rules')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('More people each time')]},
          chart: Chart('column', 87.5, 160, 1440, 690, [0, 60, 1440, 560], [
            Series('This year', values, pink, labels: const Style(34, ink, bold: true)),
            // Over the first: its left part, 85 of 130, lies on the pink and
            // has the two inks' colour.
            Series('Last year', [for (final v in values) v * 3 ~/ 4], Split(multiply(pink, blue), blue, 85 / 130)),
          ], categories: quarters, gap: 50, overlap: 65, alt: altOf('People at each evening, this year against last'))),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('Good mistakes\nare free samples.')],
        1: [Para('Overheard at table four')],
      }),
    ],
  );
}
