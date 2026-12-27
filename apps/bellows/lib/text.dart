// From what whisper wrote to what is typed: its stage directions and the
// phrases it invents from noise go, spoken punctuation becomes punctuation,
// and nothing is left that could act as a key press on its own.
import 'config.dart';

/// What whisper writes about sounds: [BLANK_AUDIO], (wind), *music*, ♪.
final _annotation = RegExp(r'\[[^\]\n]*\]|\([^)\n]*\)|\*[^*\n]*\*|[♪♫]+');

/// Said by whisper over silence and noise, out of its training subtitles.
const _inventions = {
  'you', 'thank you', 'thanks', 'thank you very much', 'thanks for watching',
  'thank you for watching', 'please subscribe', 'bye', 'bye bye', 'the end', 'so', 'okay', 'uh', 'um', //
};
final _credits = RegExp(r'subtitles? (by|from)|amara\.org|transcribed by', caseSensitive: false);

/// Whisper's text, or '' when there were no words in it. [speech] is how long
/// the voice was heard: the invented phrases only come from next to none.
String cleanTranscript(String raw, {required Duration speech}) {
  var t = raw.replaceAll(_annotation, ' ');
  // One line: only the user's "new line" starts another.
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(t) || _credits.hasMatch(t)) return '';
  final bare = t.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N} ]', unicode: true), '').trim();
  if (speech < const Duration(milliseconds: 900) && _inventions.contains(bare)) return '';
  return t;
}

const _marks = {
  'comma': ',',
  'full stop': '.',
  'question mark': '?',
  'exclamation mark': '!',
  'exclamation point': '!',
};

String _spoken(String t) {
  for (final e in _marks.entries) {
    // Whisper often puts its own punctuation around the words.
    t = t.replaceAll(
        RegExp('[ \\t]*[,.;:!?]?[ \\t]*\\b${e.key.replaceAll(' ', r'[ -]?')}\\b(?!-)[,.;:!?]*', caseSensitive: false),
        e.value);
  }
  for (final (words, breaks) in const [('new[ -]?paragraph', '\n\n'), ('new[ -]?line', '\n')]) {
    t = t.replaceAll(RegExp('[ \\t]*\\b$words\\b[,.;:!?]*[ \\t]*', caseSensitive: false), breaks);
  }
  return t;
}

String _capitalise(String t) => t.replaceAllMapped(
      RegExp(r'(^[^\p{L}\p{N}]*|(?<!\b(?:e\.g|i\.e|etc|vs))[.!?]["”’)]?[ \t]+|\n[ \t]*)(\p{Ll})',
          unicode: true, caseSensitive: false),
      (m) => '${m[1]}${m[2]!.toUpperCase()}',
    );

/// Control characters (a terminal obeys them) and the ones that reorder text.
final _unsafe = RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');

String tidy(String text, Settings s) {
  var t = text.replaceAll('\t', ' ').replaceAll(_unsafe, '');
  if (s.spokenCommands) t = _spoken(t);
  t = t.replaceAll(RegExp(r' {2,}'), ' ').trim();
  if (s.capitalise) t = _capitalise(t);
  // trim() took the line breaks at both ends: Enter is never typed last.
  return t;
}

/// Programs where Enter runs what is on the line.
final _terminal = RegExp(
    r'(meniscus|terminal|kitty|^foot|alacritty|wezterm|konsole|xterm|ghostty|tilix|ptyxis|^org\.gnome\.Console)',
    caseSensitive: false);

/// In a terminal a line break would run the command: it becomes a space.
String forApp(String text, String appId) =>
    _terminal.hasMatch(appId) ? text.replaceAll(RegExp(r'\s*\n\s*'), ' ') : text;

/// Pieces of about [size] characters, cut at spaces where there are some,
/// never inside a character.
List<String> chunks(String text, [int size = 32]) {
  final runes = text.runes.toList();
  final out = <String>[];
  var from = 0;
  while (from < runes.length) {
    var to = from + size;
    if (to >= runes.length) {
      to = runes.length;
    } else {
      final space = runes.lastIndexOf(0x20, to - 1);
      if (space > from) to = space + 1;
    }
    out.add(String.fromCharCodes(runes, from, to));
    from = to;
  }
  return out;
}
