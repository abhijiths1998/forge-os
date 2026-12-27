// Builds assets/emoji.json from Unicode's emoji-test.txt and CLDR's English
// annotations (both under the Unicode License v3):
//   dart run tool/gen_emoji.dart <folder with emoji-test.txt,
//                                 annotations.xml, annotationsDerived.xml>
import 'dart:convert';
import 'dart:io';

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String _bare(String s) => s.replaceAll('\uFE0F', '');

void main(List<String> args) {
  final dir = args.first;
  final keywords = <String, List<String>>{};
  final annotation = RegExp(r'<annotation cp="([^"]+)">([^<]*)</annotation>');
  for (final f in ['annotations.xml', 'annotationsDerived.xml']) {
    for (final m in annotation.allMatches(File('$dir/$f').readAsStringSync())) {
      keywords[_bare(_unescape(m[1]!))] = [for (final k in _unescape(m[2]!).split('|')) k.trim().toLowerCase()];
    }
  }

  final groups = <String>[];
  final list = <Map<String, Object>>[];
  final byName = <String, Map<String, Object>>{};
  var group = '', version = '';
  final line = RegExp(r'^([0-9A-F ]+?)\s*; fully-qualified\s*# (\S+) E(\S+) (.+)$');
  for (final l in File('$dir/emoji-test.txt').readAsLinesSync()) {
    if (l.startsWith('# Version:')) version = l.split(':')[1].trim();
    if (l.startsWith('# group:')) group = l.substring(8).trim();
    final m = line.firstMatch(l);
    if (m == null || group == 'Component') continue;
    final chars = m[2]!, name = m[4]!;
    final tones = {for (final r in chars.runes) if (r >= 0x1F3FB && r <= 0x1F3FF) r - 0x1F3FB};
    if (tones.isNotEmpty) {
      // Only the variants where everyone has the same tone.
      if (tones.length != 1) continue;
      final colon = name.indexOf(': ');
      final rest = colon < 0 ? <String>[] : name.substring(colon + 2).split(', ').where((p) => !p.endsWith('skin tone')).toList();
      var base = colon < 0 ? name : name.substring(0, colon);
      if (rest.isNotEmpty) base = '$base: ${rest.join(', ')}';
      final entry = byName[base];
      if (entry != null) (entry.putIfAbsent('t', () => List<String>.filled(5, '')) as List<String>)[tones.first] = chars;
      continue;
    }
    if (!groups.contains(group)) groups.add(group);
    final kw = (keywords[_bare(chars)] ?? const <String>[]).where((k) => k != name.toLowerCase()).toList();
    final entry = <String, Object>{'c': chars, 'n': name, 'g': groups.indexOf(group), 'v': double.parse(m[3]!), if (kw.isNotEmpty) 'k': kw};
    list.add(entry);
    byName[name] = entry;
  }
  for (final e in list) {
    final t = e['t'] as List<String>?;
    if (t != null && t.contains('')) e.remove('t');
  }
  File('assets/emoji.json').writeAsStringSync(jsonEncode({'version': version, 'groups': groups, 'emoji': list}));
  stdout.writeln('Emoji $version: ${list.length} emoji, ${list.where((e) => e.containsKey('t')).length} with skin tones');
}
