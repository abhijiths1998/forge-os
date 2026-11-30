import 'package:flutter_test/flutter_test.dart';
import 'package:forge_notes/caption_ocr.dart';

// What fn-ocr.ps1 read from three Teams-style caption frames (Segoe UI,
// names 11 pt, captions 15 pt), one second apart.
const ocr = '''
{"frame":"000001.png","lines":[{"text":"Anu Thomas","x":50,"y":13,"w":85,"h":11},{"text":"Can everyone hear me? Let us start with","x":52,"y":38,"w":350,"h":20}]}
{"frame":"000002.png","lines":[{"text":"Anu Thomas","x":50,"y":13,"w":85,"h":11},{"text":"Can everyone hear me? Let us start with the release plan for Friday.","x":52,"y":38,"w":591,"h":20},{"text":"Ravi Kumar (Guest)","x":51,"y":75,"w":129,"h":13},{"text":"Yes, loud and clear.","x":51,"y":100,"w":170,"h":18}]}
{"frame":"000003.png","lines":[{"text":"Ravi Kumar (Guest)","x":51,"y":13,"w":129,"h":13},{"text":"Yes, loud and clear.","x":51,"y":38,"w":170,"h":18},{"text":"Kavya S","x":51,"y":75,"w":52,"h":14},{"text":"QA will sign off on Thursday, then we ship","x":52,"y":100,"w":372,"h":20},{"text":"on Friday morning.","x":52,"y":130,"w":167,"h":20}]}
''';

const times = {
  '000001.png': Duration(seconds: 1),
  '000002.png': Duration(seconds: 2),
  '000003.png': Duration(seconds: 3),
};

OcrLine line(String t, int y, int h) => OcrLine(t, 50, y, 300, h);

void main() {
  test('who said what, each caption once in its fullest form', () {
    final c = captionsFromFrames(parseOcr(ocr, times));
    expect([for (final l in c) '${l.start.inSeconds} ${l.speaker}: ${l.text}'], [
      '1 Anu Thomas: Can everyone hear me? Let us start with the release plan for Friday.',
      '2 Ravi Kumar: Yes, loud and clear.',
      '3 Kavya S: QA will sign off on Thursday, then we ship on Friday morning.',
    ]);
  });

  test('"Name: text" on one line (Zoom, Meet)', () {
    final e = frameEntries([line('Anu Thomas: shall we begin?', 10, 18), line('Ravi: yes', 40, 18)], {});
    expect(e, [('Anu Thomas', 'shall we begin?'), ('Ravi', 'yes')]);
  });

  test('text at the top whose name scrolled away continues that speaker', () {
    final frames = [
      OcrFrame(const Duration(seconds: 1), [line('Anu Thomas', 10, 11), line('First we look at the numbers for the', 30, 20)]),
      OcrFrame(const Duration(seconds: 4), [
        line('numbers for the quarter and then the plan.', 10, 20), // name and first line scrolled out
        line('Ravi Kumar', 40, 11),
        line('Sounds good.', 60, 20),
      ]),
    ];
    final c = captionsFromFrames(frames);
    expect(c.map((l) => l.speaker), ['Anu Thomas', 'Ravi Kumar']);
    expect(c.first.text, 'First we look at the numbers for the quarter and then the plan.');
  });

  test('a corrected caption replaces the earlier wording', () {
    final frames = [
      OcrFrame(const Duration(seconds: 1), [line('Kavya S', 10, 11), line('We ship on fried a morning', 30, 20)]),
      OcrFrame(const Duration(seconds: 2), [line('Kavya S', 10, 11), line('We ship on Friday morning.', 30, 20)]),
    ];
    expect(captionsFromFrames(frames).single.text, 'We ship on Friday morning.');
  });

  test('a short caption line is not taken for a name', () {
    // "Okay" looks like a name but isn't smaller than what follows.
    final e = frameEntries([line('Anu Thomas', 10, 11), line('Okay', 30, 20), line('Ravi Kumar', 60, 11), line('Right.', 80, 20)], {});
    expect(e, [('Anu Thomas', 'Okay'), ('Ravi Kumar', 'Right.')]);
  });

  test('avatars (read as "O" or initials) are not text', () {
    // From a real run: the avatar circle comes back as its own "O" line.
    final e = frameEntries([
      OcrLine('Anu Thomas', 100, 25, 171, 24),
      OcrLine('O', 20, 26, 56, 54),
      OcrLine('Can everyone hear me?', 103, 75, 400, 42),
      OcrLine('RK', 20, 150, 56, 54),
      OcrLine('Ravi Kumar (Guest)', 102, 149, 259, 28),
      OcrLine('Yes.', 102, 199, 80, 38),
    ], {});
    expect(e, [('Anu Thomas', 'Can everyone hear me?'), ('Ravi Kumar', 'Yes.')]);
  });

  test('specks from a frame caught mid-scroll are dropped, a real "OK" is kept', () {
    // From a real run: a lone "a" in small type above the captions.
    final e = frameEntries([
      OcrLine('a', 103, 85, 18, 22),
      OcrLine('QA will sign off on Thursday, then we ship', 101, 149, 577, 42),
      OcrLine('on Friday morning.', 103, 199, 300, 42),
      OcrLine('Ravi Kumar', 102, 260, 160, 24),
      OcrLine('OK', 102, 300, 40, 42),
    ], {});
    expect(e, [(null, 'QA will sign off on Thursday, then we ship on Friday morning.'), ('Ravi Kumar', 'OK')]);
  });

  test('real Teams frame: a name before a caption as short as a name', () {
    // Read off a real Teams call (Segoe UI): names 15 px, captions 20 px, but
    // "I don't know what to do." has no g/p/y and is 15 px too.
    final e = frameEntries([
      OcrLine('This is the problem set for now.', 637, 17, 277, 20),
      OcrLine('So this is the problem.', 638, 66, 196, 20),
      OcrLine("Still, I'm not.", 638, 163, 107, 18),
      OcrLine('Abhijith S Varma', 637, 191, 113, 15),
      OcrLine('No. So this is the problem.', 639, 212, 231, 20),
      OcrLine('Umesh Ramanathan', 637, 288, 130, 15),
      OcrLine("I don't know what to do.", 639, 310, 214, 15),
      OcrLine('Abhijith S Varma', 637, 337, 113, 15),
      OcrLine('This is the problem with data engineering this is a bad', 637, 358, 477, 20),
      OcrLine('x', 1878, 26, 15, 15),
    ], {});
    expect(e, [
      // Three captions of someone whose name scrolled out: one row each.
      (null, 'This is the problem set for now.'),
      (null, 'So this is the problem.'),
      (null, "Still, I'm not."),
      ('Abhijith S Varma', 'No. So this is the problem.'),
      ('Umesh Ramanathan', "I don't know what to do."),
      ('Abhijith S Varma', 'This is the problem with data engineering this is a bad'),
    ]);
  });

  test('real Teams frame: pop-ups outside the captions column are ignored', () {
    // A Teams audio menu and share tray over the captions box.
    final e = frameEntries([
      OcrLine('Voice isolation', 327, 9, 111, 14),
      OcrLine('More audio settings', 284, 73, 154, 18),
      OcrLine('Umesh Ramanathan', 638, 45, 136, 11),
      OcrLine('Then the transcription. How will it work?', 637, 66, 354, 20),
      OcrLine('Umesh Ramanathan', 638, 94, 136, 11),
      OcrLine('Yeah, I can hear you.', 637, 115, 180, 20),
      OcrLine("I'm not able to hear you.", 639, 163, 214, 20),
      OcrLine('Forge Notes', 1262, 142, 94, 17),
    ], {});
    expect(e, [
      ('Umesh Ramanathan', 'Then the transcription. How will it work?'),
      ('Umesh Ramanathan', 'Yeah, I can hear you.'),
      ('Umesh Ramanathan', "I'm not able to hear you."),
    ]);
  });

  test('close buttons and badges read as text are dropped', () {
    // From a real Teams call: an "x" button and a "9" badge beside captions.
    final e = frameEntries([
      OcrLine('Umesh Ramanathan', 100, 20, 200, 24),
      OcrLine('x', 1800, 22, 20, 20),
      OcrLine('OK, cool.', 100, 60, 120, 40),
      OcrLine('9', 1700, 62, 20, 40),
    ], {});
    expect(e, [('Umesh Ramanathan', 'OK, cool.')]);
  });

  test('names: guest tags dropped', () {
    expect(cleanName('Ravi Kumar (Guest)'), 'Ravi Kumar');
    expect(cleanName('Anu (Unverified)'), 'Anu');
  });

  test('frame times from ffmpeg showinfo', () {
    const err = '[Parsed_showinfo_3 @ 0x1] n:   0 pts:      0 pts_time:0       duration: 1\n'
        '[Parsed_showinfo_3 @ 0x1] n:   1 pts:      3 pts_time:3       duration: 1\n';
    expect(showinfoTimes(err), [Duration.zero, const Duration(seconds: 3)]);
  });

  test('saved captions read back', () {
    final c = captionsFromFrames(parseOcr(ocr, times));
    final back = captionLinesFromJsonl(captionLinesToJsonl(c));
    expect(back.map((l) => l.speaker), ['Anu Thomas', 'Ravi Kumar', 'Kavya S']);
    expect(back[1].start, const Duration(seconds: 2));
  });
}
