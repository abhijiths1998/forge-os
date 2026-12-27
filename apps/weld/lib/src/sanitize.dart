// Everything a phone sends (names, notifications, file names, media titles)
// is untrusted: it is shown as plain text, on one line unless asked, with no
// control or direction-changing characters, and never longer than asked.

final _hidden = RegExp(
    '[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u00AD\u061C\u180E\u200B-\u200F\u2028-\u202E\u2060-\u2064\u2066-\u206F\uFEFF\uFFF9-\uFFFB]');

/// One line of at most [max] characters.
String clean(Object? value, {int max = 120, bool lines = false}) {
  if (value is! String) return '';
  // Bound the work before the patterns run: a phone can send megabytes.
  var s = value.length > max * 4 ? value.substring(0, max * 4) : value;
  s = s.replaceAll(_hidden, '');
  if (lines) {
    s = s.replaceAll('\t', ' ').replaceAll(RegExp(r'\n{3,}'), '\n\n');
  } else {
    s = s.replaceAll(RegExp(r'\s+'), ' ');
  }
  s = s.trim();
  if (s.runes.length <= max) return s;
  return '${String.fromCharCodes(s.runes.take(max - 1))}…';
}

/// KDE Connect's ids are letters, digits, '_' and '-'; anything else never
/// becomes part of an object path or a folder name.
bool validId(String id) => RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id);
