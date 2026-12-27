// The emoji set (assets/emoji.json, built by tool/gen_emoji.dart from
// Unicode's emoji-test.txt and CLDR's English names and keywords).
import 'dart:convert';

import 'search.dart';

class Emoji {
  Emoji(this.chars, this.name, this.group, this.version, this.keywords, this.tones)
      : _name = name.toLowerCase(),
        _keywords = keywords.join(' · ');

  final String chars;
  final String name;
  final int group;
  final double version;
  final List<String> keywords;

  /// Light to dark, or empty.
  final List<String> tones;
  final String _name;
  final String _keywords;

  /// With skin tone [tone] (1-5; 0: none).
  String toned(int tone) => tone == 0 || tones.isEmpty ? chars : tones[tone - 1];

  /// A match in the name counts for more than one in the keywords.
  int? match(String query) {
    final inName = score(query, _name);
    final inAll = score(query, '$_name · $_keywords');
    if (inAll == null) return null;
    return inName == null ? inAll : inName * 3 + inAll;
  }
}

class EmojiSet {
  EmojiSet(this.version, this.groups, this.all) : byChars = {for (final e in all) ...{e.chars: e, for (final t in e.tones) t: e}};

  factory EmojiSet.parse(String json) {
    final m = jsonDecode(json) as Map<String, dynamic>;
    return EmojiSet(m['version'] as String, (m['groups'] as List).cast<String>(), [
      for (final e in (m['emoji'] as List).cast<Map<String, dynamic>>())
        Emoji(e['c'] as String, e['n'] as String, e['g'] as int, (e['v'] as num).toDouble(),
            (e['k'] as List?)?.cast<String>() ?? const [], (e['t'] as List?)?.cast<String>() ?? const []),
    ]);
  }

  final String version;
  final List<String> groups;
  final List<Emoji> all;
  final Map<String, Emoji> byChars;

  List<Emoji> search(String query) => rank(query, all, (e, q) => e.match(q));
}
