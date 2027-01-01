// Swiss: white space, one red, very large type.
import 'common.dart';

Presentation swiss() {
  const red = '#e6231e', ink = '#111111', grey = '#555555', white = '#ffffff';
  final t = Theme('Swiss', white, ink, grey, const [red, ink, '#8a8a8a', '#c9c9c9', '#7a1512', '#f0807d'], grotesk, grotesk);
  theme = t;

  const heading = Style(64, ink, font: '+mj', bold: true, spacing: -2);
  const head = Style(46, ink, bold: true), sub = Style(25, grey);
  final title = Place.at('title', 0, 80, 150, 1440, 1, [heading]);

  return Presentation(
    t,
    title: heading,
    body: const Style(30, grey),
    background: white,
    layouts: [
      layout(cover, under: [circle(1160, 400, 430, red)], places: [
        Place.at('ctrTitle', 0, 80, 420, 1200, 2, [const Style(230, ink, font: '+mj', bold: true, spacing: -10)]),
        Place.at('subTitle', 1, 90, 830, 700, 1, [const Style(30, ink, bold: true)]),
      ]),
      layout(pointsLayout, under: [
        rect(0, 0, 520, 900, red),
        for (var i = 0; i < 3; i++) rect(620, 160 + i * 210, 900, 4, ink),
      ], places: [
        Place.at('title', 0, 70, 160, 430, 2, [const Style(92, white, font: '+mj', bold: true, spacing: -3)]),
        for (var i = 0; i < 3; i++) point(i + 1, 620, 250 + i * 210, 900, head, sub),
      ]),
      layout(chartLayout, places: [title, Place('chart', 1, 67.5, 155, 1470, 669, [sub])]),
      layout(twoColumns, under: [rect(80, 220, 680, 4, ink), rect(840, 220, 680, 4, red)], places: [
        title,
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 80 + i * 760.0, 310, 680, 5, [head, const Style(30, grey)], befores: [0, 24], height: 460),
      ]),
      layout(statement, background: red, under: [
        words(70, 420, '“', const Style(420, white, bold: true), w: 240, decoration: true),
      ], places: [
        Place.at('title', 0, 330, 330, 1220, 3, [const Style(92, white, font: '+mj', bold: true, spacing: -3)]),
        Place.at('body', 1, 334, 700, 1100, 1, [const Style(30, white)]),
      ]),
      layout(titleOnly, under: [rect(80, 220, 160, 12, red)], places: [title]),
      layout(blank),
      layout(pictureLayout, under: [rect(840, 0, 760, 900, '#f1f1f1')], places: [
        Place.at('title', 0, 80, 200, 700, 2, [const Style(92, ink, font: '+mj', bold: true, spacing: -3)]),
        Place('pic', 1, 840, 0, 760, 900, [sub]),
        Place.at('body', 2, 80, 500, 640, 5, [const Style(34, grey)], height: 320),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('Less,\nbetter.')],
        1: [Para('Studio review')],
      }, extra: [words(1510, 830, '2027', const Style(30, ink, bold: true, align: 'r'), w: 200)]),
      Slide(pointsLayout, words: {0: const [Para('What\nmatters')], ...threePoints()}),
      Slide(chartLayout,
          words: const {0: [Para('Six quarters, one direction')]},
          // A circle a quarter, higher and larger the more it was. The plot
          // has 3.2 units a sign-up, 0 at y 760, and is large enough that the
          // largest circle (a quarter of its height) is as the design's.
          chart: Chart('bubble', 67.5, 155, 1470, 669, [0, 0, 1470, 669], [
            Series('Sign-ups', values, ink, sizes: values, points: const {5: red}, labels: const Style(34, white, bold: true, align: 'ctr'), position: 'ctr'),
          ], across: const [1, 2, 3, 4, 5, 6], xMin: .5, xMax: 6.5, min: -20, yMax: 189, alt: altOf('Sign-ups by quarter')),
          extra: [for (var i = 0; i < 6; i++) words(190 + i * 245, 850, quarters[i], const Style(24, ink, align: 'ctr'), w: 120)]),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('Design is what\nis left when you\nstop adding.')],
        1: [Para('Closing thought')],
      }),
    ],
  );
}
