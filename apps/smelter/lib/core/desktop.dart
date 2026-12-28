// Desktop entries: reading the few keys Smelter uses from a package's, and
// writing its own, escaped, so nothing in a name can add a line or a command.
import 'base.dart';

/// The [Desktop Entry] group's keys, values unescaped.
Map<String, String> parseDesktop(String text) {
  final out = <String, String>{};
  var inside = false;
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.startsWith('[')) {
      inside = t == '[Desktop Entry]';
      continue;
    }
    final eq = t.indexOf('=');
    if (!inside || eq <= 0 || t.startsWith('#')) continue;
    out.putIfAbsent(t.substring(0, eq).trim(), () => _unescape(t.substring(eq + 1).trim()));
  }
  return out;
}

String _unescape(String v) => v.replaceAllMapped(
    RegExp(r'\\(.)'), (m) => switch (m[1]) { 's' => ' ', 'n' => '\n', 't' => '\t', 'r' => '\r', _ => m[1]! });

/// An Exec line as arguments, by the desktop entry rules (no shell).
List<String> splitExec(String exec) {
  final out = <String>[];
  final word = StringBuffer();
  var quoted = false, any = false;
  for (var i = 0; i < exec.length; i++) {
    final c = exec[i];
    if (quoted && c == r'\' && i + 1 < exec.length) {
      word.write(exec[++i]);
    } else if (c == '"') {
      quoted = !quoted;
      any = true;
    } else if (!quoted && (c == ' ' || c == '\t' || c == '\n')) {
      if (any || word.isNotEmpty) out.add('$word');
      word.clear();
      any = false;
    } else {
      word.write(c);
    }
  }
  if (any || word.isNotEmpty) out.add('$word');
  return out;
}

/// A string value: one line, backslashes escaped.
String escapeValue(String s) => clean(s, 4000).replaceAll(r'\', r'\\');

/// One Exec argument: % doubled, quoted when it has anything reserved, then
/// escaped once more as a string value.
String execArg(String a) {
  if (a.contains(RegExp(r'[\x00-\x1f\x7f]'))) throw Refused('A path has control characters.');
  var t = a.replaceAll('%', '%%');
  if (t.isEmpty || t.contains(RegExp('[ \t"\'\\\\><~|&;\$*?#()`=]'))) {
    t = '"${t.replaceAllMapped(RegExp(r'["`$\\]'), (m) => '\\${m[0]}')}"';
  }
  return t.replaceAll(r'\', r'\\');
}

const fieldCodes = {'%f', '%F', '%u', '%U'};

String desktopEntry({
  required String name,
  required List<String> exec,
  String? comment,
  String? icon,
  String? categories,
  String? fieldCode,
  required String id,
}) {
  final cats = (categories ?? '').split(';').where((c) => RegExp(r'^[A-Za-z0-9-]+$').hasMatch(c)).join(';');
  return [
    '[Desktop Entry]',
    'Type=Application',
    'Name=${escapeValue(name.isEmpty ? id : name)}',
    if (comment != null && comment.isNotEmpty) 'Comment=${escapeValue(comment)}',
    'Exec=${[...exec.map(execArg), if (fieldCodes.contains(fieldCode)) fieldCode!].join(' ')}',
    if (icon != null) 'Icon=${escapeValue(icon)}',
    'Terminal=false',
    if (cats.isNotEmpty) 'Categories=$cats;',
    'X-Smelter=1',
    'X-Smelter-Id=$id',
    '',
  ].join('\n');
}
