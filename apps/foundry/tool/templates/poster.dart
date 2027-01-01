// Poster: one loud colour and letters that fill the slide.
//
// Anton is much narrower than what a computer without it takes instead, so
// its boxes are wide and tall, with the words in the middle of the height: a
// line that has to wrap elsewhere still has room.
import 'common.dart';

Presentation poster() {
  const yellow = '#ffdf00', black = '#0d0d0d', white = '#ffffff';
  final t = Theme('Poster', yellow, black, black, const [black, '#ff4d2e', '#2b6ef2', '#1aa37a', '#8a4fd8', '#d81b72'], anton, jakarta);
  theme = t;

  // Anton has one weight.
  const heading = Style(120, black, font: '+mj');
  const note = Style(30, black, bold: true);
  final title = Place.at('title', 0, 70, 190, 1460, 1, [heading]);

  // A band of the points slide: a line of large letters, and under it at the
  // right a few small words.
  Place band(String type, int idx, int i, String colour, String small) {
    final big = Style(135, colour, font: '+mj');
    final sub = Style(30, small, bold: true, align: 'r');
    return Place(type, idx, 70, i * 300 + 55, 1460, 235, [big, sub], befores: [0, 10]);
  }

  return Presentation(
    t,
    title: heading,
    body: const Style(34, black, bold: true),
    background: yellow,
    layouts: [
      layout(cover, under: [rect(60, 490, 1480, 360, black)], places: [
        Place.at('ctrTitle', 0, 60, 440, 1580, 1, [const Style(430, black, font: '+mj')]),
        Place('subTitle', 1, 100, 515, 1420, 340, [const Style(200, yellow, font: '+mj', line: .86)], anchor: 'ctr'),
      ]),
      layout(pointsLayout, background: black, under: [rect(0, 0, 1600, 300, yellow), rect(0, 600, 1600, 300, white)], places: [
        band('title', 0, 0, black, black),
        band('body', 1, 1, yellow, white),
        band('body', 2, 2, black, black),
      ]),
      layout(chartLayout, places: [
        Place.at('title', 0, 70, 560, 1460, 1, [const Style(560, black, font: '+mj')]),
        Place.at('body', 2, 80, 700, 1440, 1, [const Style(54, black, bold: true)]),
        Place('chart', 1, 80, 760, 1440, 50, [note]),
      ]),
      layout(twoColumns, under: [rect(0, 0, 1600, 260, black)], places: [
        Place.at('title', 0, 70, 195, 1460, 1, [const Style(130, yellow, font: '+mj')]),
        for (var i = 0; i < 2; i++) Place.at('body', i + 1, 70 + i * 760.0, 380, 700, 5, [const Style(56, black, font: '+mj'), const Style(34, black, bold: true)], befores: [0, 24], height: 440),
      ]),
      layout(statement, background: white, under: [rect(0, 0, 800, 900, black)], places: [
        Place.at('title', 0, 70, 400, 690, 2, [const Style(200, yellow, font: '+mj', line: 1.1)]),
        Place.at('body', 1, 870, 430, 680, 3, [const Style(50, black, bold: true)], height: 320),
      ]),
      layout(titleOnly, places: [title]),
      layout(blank),
      layout(pictureLayout, under: [rect(820, 0, 780, 900, black)], places: [
        Place.at('title', 0, 70, 220, 720, 2, [const Style(110, black, font: '+mj')], height: 320),
        Place('pic', 1, 870, 80, 680, 740, [const Style(30, white)]),
        Place.at('body', 2, 70, 560, 680, 4, [const Style(40, black, bold: true)], height: 280),
      ]),
    ],
    slides: [
      Slide(cover, words: const {
        0: [Para('GO BIG')],
        1: [Para('OR GO HOME EARLY')],
      }),
      Slide(pointsLayout, words: {
        0: pair('SAY IT ONCE', 'Short words, large letters'),
        1: pair('SHOW ONE PICTURE', 'Not six small ones'),
        2: pair('STOP TALKING', 'Leave them wanting the next slide'),
      }),
      Slide(chartLayout,
          words: const {
            0: [Para('96%')],
            2: [Para('of the seats were gone by Friday')],
          },
          chart: Chart('bar', 80, 760, 1440, 50, [0, 0, 1440, 50], [
            Series('Gone', const [96], black),
            Series('Left', const [4], white),
          ], categories: const ['Seats'], alt: 'Chart: one bar, 96 of 100 seats gone, 4 left.')),
      Slide(twoColumns, words: twoColumnWords),
      Slide(pictureLayout, words: pictureWords),
      Slide(statement, words: const {
        0: [Para('BE\nBRIEF.')],
        1: [Para('Everyone in this room\nhas somewhere\nbetter to be.')],
      }),
    ],
  );
}
