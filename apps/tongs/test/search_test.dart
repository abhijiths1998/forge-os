import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongs/emoji.dart';
import 'package:tongs/search.dart';
import 'package:tongs/symbols.dart';

void main() {
  test('start beats word start beats middle; ties keep the order', () {
    final r = rank('cat', ['concatenate', 'a cat', 'catalog', 'dog', 'the cat', 'cat'], (String i, q) => score(q, i));
    expect(r, ['cat', 'catalog', 'a cat', 'the cat', 'concatenate']);
  });

  test('every word must match; no query keeps everything', () {
    int? by(String item, String q) => score(q, item);
    expect(rank('red heart', ['red heart', 'heart', 'red'], by), ['red heart']);
    expect(rank('  ', ['b', 'a'], by), ['b', 'a']);
  });

  group('emoji data', () {
    final set = EmojiSet.parse(File('assets/emoji.json').readAsStringSync());

    test('the whole set is there', () {
      expect(double.parse(set.version), greaterThanOrEqualTo(17));
      expect(set.all.length, greaterThan(1900));
      expect(set.groups, hasLength(9));
      expect(set.all.map((e) => e.chars).toSet(), hasLength(set.all.length));
      expect(set.all.where((e) => e.keywords.isEmpty).length, lessThan(20));
    });

    test('search by name and keyword', () {
      expect(set.search('grinning face').first.chars, '😀');
      expect(set.search('thumbs up').first.chars, '👍');
      expect(set.search('lol').map((e) => e.chars), contains('😂'));
      expect(set.search('flag india').first.chars, '🇮🇳');
      expect(set.search('qqqqqq'), isEmpty);
    });

    test('skin tones', () {
      final wave = set.byChars['👋']!;
      expect(wave.tones, hasLength(5));
      expect(wave.toned(0), '👋');
      expect(wave.toned(1), '👋🏻');
      expect(wave.toned(5), '👋🏿');
      expect(set.byChars['👋🏽'], same(wave));
      expect(set.byChars['😀']!.toned(3), '😀');
      expect(set.all.where((e) => e.tones.isNotEmpty).length, greaterThan(300));
    });
  });

  test('symbols', () {
    expect(searchSymbols('euro').first.chars, '€');
    expect(searchSymbols('right arrow').first.chars, '→');
    expect(searchSymbols('π').single.name, 'pi');
    expect(symbols.map((s) => s.group).toSet(), hasLength(symbolGroups.length));
  });
}
