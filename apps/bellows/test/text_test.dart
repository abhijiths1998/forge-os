import 'package:bellows/config.dart';
import 'package:bellows/text.dart';
import 'package:flutter_test/flutter_test.dart';

const long = Duration(seconds: 3), short = Duration(milliseconds: 300);
const s = Settings();

void main() {
  group('what whisper wrote', () {
    test('sounds are not words', () {
      for (final noise in ['[BLANK_AUDIO]', ' (wind blowing) ', '*music*', '♪♪', '[ Silence ]\n(coughs)', ' . ']) {
        expect(cleanTranscript(noise, speech: long), '', reason: noise);
      }
      expect(cleanTranscript(' Hello [MUSIC] there.\n And more.', speech: long), 'Hello there. And more.');
    });

    test('phrases invented from almost no sound go, said ones stay', () {
      expect(cleanTranscript(' Thank you.', speech: short), '');
      expect(cleanTranscript(' you', speech: short), '');
      expect(cleanTranscript(' Thank you.', speech: long), 'Thank you.');
      expect(cleanTranscript('Subtitles by the Amara.org community', speech: long), '');
      expect(cleanTranscript('Yes.', speech: short), 'Yes.');
    });

    test('other scripts are words too', () {
      expect(cleanTranscript(' नमस्ते दुनिया ', speech: short), 'नमस्ते दुनिया');
      expect(cleanTranscript('こんにちは。', speech: short), 'こんにちは。');
    });
  });

  group('tidy', () {
    test('spoken punctuation, with or without whisper\'s own', () {
      expect(tidy('Send it by Friday, comma, thank you full stop', s), 'Send it by Friday, thank you.');
      expect(tidy('is it ready question mark yes exclamation mark', s), 'Is it ready? Yes!');
      expect(tidy('Dear Sam comma new line thanks.', s), 'Dear Sam,\nThanks.');
      expect(tidy('One. New paragraph. Two', s), 'One.\n\nTwo');
    });

    test('words that only contain them are left', () {
      expect(tidy('a comma-free commander stopped', s), 'A comma-free commander stopped');
      expect(tidy('The commander is here', s), 'The commander is here');
      expect(tidy('a period of time', s), 'A period of time');
    });

    test('Enter is never last or first', () {
      expect(tidy('new line', s), '');
      expect(tidy('hello new line', s), 'Hello');
      expect(tidy('new paragraph hello', s), 'Hello');
    });

    test('capitals, and both rules off', () {
      expect(tidy('one. two, e.g. three', s), 'One. Two, e.g. three');
      expect(tidy('élan vital. ça va', s), 'Élan vital. Ça va');
      const off = Settings(spokenCommands: false, capitalise: false);
      expect(tidy('hello comma world', off), 'hello comma world');
    });

    test('nothing that acts as a key', () {
      expect(tidy('a\x1b[31m\x03b\u202ec\rd', const Settings(capitalise: false)), 'a[31mbcd');
    });
  });

  test('a terminal gets no line breaks', () {
    expect(forApp('ls\nrm x', 'org.forgeos.meniscus'), 'ls rm x');
    expect(forApp('ls\nrm x', 'foot'), 'ls rm x');
    expect(forApp('a\nb', 'org.gnome.TextEditor'), 'a\nb');
  });

  test('chunks keep every character', () {
    final text = 'héllo wörld 🎉🎉 ${'x' * 80} end';
    final pieces = chunks(text, 16);
    expect(pieces.join(), text);
    expect(pieces.every((p) => p.runes.length <= 16), isTrue);
  });

  test('settings survive nonsense', () {
    final bad = Settings.fromJson({'language': '--output-file', 'silenceSeconds': 99, 'maxSeconds': 'x', 'useGpu': 1});
    expect(bad.language, 'auto');
    expect(bad.silenceSeconds, 6);
    expect(bad.maxSeconds, 60);
    expect(bad.useGpu, isTrue);
    expect(Settings.fromJson(const Settings(language: 'hi').toJson()).language, 'hi');
  });
}
