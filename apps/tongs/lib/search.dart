// Search ranking: every word typed must be found; the start of the text
// beats the start of a word, which beats the middle of one. Ties keep the
// list's own order (newest first, or Unicode's).

final _word = RegExp(r'[a-z0-9]');

/// How well [query] (lower case) matches [text] (lower case): higher is
/// better, null is no match.
int? score(String query, String text) {
  var total = 0;
  for (final token in query.split(' ')) {
    if (token.isEmpty) continue;
    var i = text.indexOf(token);
    if (i < 0) return null;
    var best = 1;
    while (i >= 0 && best < 3) {
      if (i == 0) {
        best = 4;
      } else if (!_word.hasMatch(text[i - 1])) {
        best = 3;
      }
      i = text.indexOf(token, i + 1);
    }
    total += best;
  }
  if (text == query) total += 100;
  return total;
}

/// [items] that match, best first.
List<T> rank<T>(String query, Iterable<T> items, int? Function(T item, String query) scoreOf) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return items.toList();
  final hits = <(int, int, T)>[];
  var i = 0;
  for (final item in items) {
    final s = scoreOf(item, q);
    if (s != null) hits.add((s, i, item));
    i++;
  }
  hits.sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : a.$2 - b.$2);
  return [for (final h in hits) h.$3];
}
