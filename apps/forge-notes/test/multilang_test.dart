import 'package:flutter_test/flutter_test.dart';
import 'package:forge_notes/captions.dart';
import 'package:forge_notes/multilang.dart';

const jsonl = '''
{"t0":0,"t1":4200,"lang":"ml","p":0.91,"text":"നമസ്കാരം, ഇന്നത്തെ മീറ്റിംഗ് തുടങ്ങാം"}
{"t0":4200,"t1":7000,"lang":"en","p":0.88,"text":"Let's start with the release."}
{"t0":9000,"t1":12500,"lang":"ta","p":0.8,"text":"வெள்ளிக்கிழமை வெளியிடலாம்"}
{"t0":13000,"t1":15000,"lang":"ml","p":0.7,"text":"  "}
{"t0":
''';

void main() {
  test('languages from the settings', () {
    expect(parseLangs('ml, ta,en'), ['ml', 'ta', 'en']);
    expect(parseLangs('ml,ml'), ['ml']);
    expect(parseLangs(''), ['en']);
    expect(parseLangs(null), ['en']);
  });

  test('which recordings need the mixed-language transcriber', () {
    expect(needsMultilang(['en']), isFalse);
    expect(needsMultilang(['auto']), isFalse);
    expect(needsMultilang(['hi']), isFalse); // no special model: whisper-cli is fine
    expect(needsMultilang(['ml']), isTrue); // IndicWhisper
    expect(needsMultilang(['en', 'hi']), isTrue);
  });

  test('segments: empty and cut-off lines are skipped', () {
    final s = parseSegments(jsonl);
    expect(s.map((e) => e.lang), ['ml', 'en', 'ta']);
    expect(s[1].start, const Duration(milliseconds: 4200));
    expect(languagesHeard(s), {'ml': 1, 'en': 1, 'ta': 1});
  });

  test('speaker names from the Teams captions of the same call', () {
    final s = parseSegments(jsonl);
    // Captions appear a little after the words start.
    attachSpeakers(s, [
      CaptionLine(const Duration(milliseconds: 1500), 'Anu', 'garbled'),
      CaptionLine(const Duration(milliseconds: 5500), 'Ravi', 'Let us start'),
      CaptionLine(const Duration(milliseconds: 10500), 'Kavya', 'garbled'),
    ]);
    expect(s.map((e) => e.speaker), ['Anu', 'Ravi', 'Kavya']);
    expect(segmentsToText(s).split('\n').first, startsWith('Anu: നമസ്കാരം'));
    final back = parseSegments(segmentsToJsonl(s));
    expect(back.map((e) => e.speaker), ['Anu', 'Ravi', 'Kavya']);
  });

  test('srt keeps each segment with its real times', () {
    final srt = segmentsToSrt(parseSegments(jsonl));
    expect(srt, contains('2\n00:00:04,200 --> 00:00:07,000\nLet\'s start with the release.\n'));
    expect(srt, contains('3\n00:00:09,000 --> 00:00:12,500\n'));
  });

  test('without speakers, one line per segment', () {
    expect(segmentsToText(parseSegments(jsonl)).trim().split('\n'), hasLength(3));
  });
}
