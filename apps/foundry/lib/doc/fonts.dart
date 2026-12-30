// The fonts a document asks for, and what draws each one that is not here.
// Microsoft's common ones have open fonts of the same widths, so lines break
// as in Word; fontconfig's own aliases choose those. For any other,
// LibreOffice takes the system's serif, sans or monospace font, going by the
// kind of font the file says it is.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'fidelity.dart';
import 'files.dart';
import 'cells.dart';

/// Microsoft's name, and the open font with its widths (lower case keys).
const sameWidths = {
  'calibri': 'Carlito',
  'cambria': 'Caladea',
  'arial': 'Liberation Sans',
  'helvetica': 'Liberation Sans',
  'times new roman': 'Liberation Serif',
  'times': 'Liberation Serif',
  'courier new': 'Liberation Mono',
  'courier': 'Liberation Mono',
  'calibri light': 'Carlito',
};

/// Of those, the ones whose widths are close rather than equal.
const nearWidths = {'calibri light', 'helvetica', 'times', 'courier'};

/// Cambria Math's stand-in is the first of these that is installed.
const mathsFonts = ['DejaVu Math TeX Gyre', 'Noto Sans Math'];

/// Symbol fonts LibreOffice maps by itself, glyph for glyph.
final _symbols = RegExp(r'^(symbol|wingdings.*|webdings|opensymbol|starsymbol)$', caseSensitive: false);

/// The kind of font, by which LibreOffice picks a stand-in.
enum FontClass { serif, sans, mono }

/// The names a document's text asks for, each with its kind where the file
/// says. [parts] are those of a .docx, .xlsx, .pptx or OpenDocument file.
Map<String, FontClass?> documentFonts(Map<String, Uint8List> parts) {
  String read(String name) => parts[name] == null ? '' : utf8.decode(parts[name]!, allowMalformed: true);
  Iterable<String> named(String pattern) => parts.keys.where(RegExp(pattern).hasMatch);

  final names = <String>{};
  final kinds = <String, FontClass>{};
  void add(String? name) {
    if (name == null) return;
    final n = unescape(name).trim();
    if (n.isNotEmpty && !n.startsWith('+') && !_symbols.hasMatch(n)) names.add(n);
  }

  String? attribute(String tag, String name) => RegExp('(?:^|\\s)$name="([^"]*)"').firstMatch(tag)?[1];

  // An Office theme's two fonts, asked for by role rather than by name.
  final theme = read(named(r'/theme/theme1?\.xml$').firstOrNull ?? '');
  String? themeFont(String which) => RegExp('<a:${which}Font>.*?<a:latin [^>]*?typeface="([^"]*)"', dotAll: true).firstMatch(theme)?[1];

  if (parts.containsKey('word/document.xml')) {
    final usedStyles = <String>{};
    void fontsOf(String xml) {
      for (final m in RegExp(r'<w:rFonts ([^>]*)>').allMatches(xml)) {
        for (final a in ['w:ascii', 'w:hAnsi']) {
          final role = attribute(m[1]!, '${a}Theme');
          // A theme role wins over a name beside it.
          add(role == null ? attribute(m[1]!, a) : themeFont(role.startsWith('major') ? 'major' : 'minor'));
        }
      }
    }

    for (final part in named(r'^word/(document|header\d*|footer\d*|footnotes|endnotes)\.xml$')) {
      final xml = read(part);
      fontsOf(xml);
      for (final m in RegExp(r'<w:(?:pStyle|rStyle|tblStyle) w:val="([^"]*)"').allMatches(xml)) {
        usedStyles.add(m[1]!);
      }
    }
    final styles = read('word/styles.xml');
    final all = <String, String>{};
    for (final m in RegExp(r'<w:style (?![^>]*/>)([^>]*)>(.*?)</w:style>', dotAll: true).allMatches(styles)) {
      final id = attribute(m[1]!, 'w:styleId') ?? '';
      all[id] = m[2]!;
      if (attribute(m[1]!, 'w:default') == '1') usedStyles.add(id);
    }
    final done = <String>{};
    final wanted = usedStyles.toList();
    while (wanted.isNotEmpty) {
      final id = wanted.removeLast();
      if (!done.add(id) || all[id] == null) continue;
      fontsOf(all[id]!);
      final parent = RegExp(r'<w:basedOn w:val="([^"]*)"').firstMatch(all[id]!)?[1];
      if (parent != null) wanted.add(parent);
    }
    fontsOf(RegExp(r'<w:docDefaults>.*?</w:docDefaults>', dotAll: true).firstMatch(styles)?[0] ?? '');
    for (final m in RegExp(r'<w:font w:name="([^"]*)">(.*?)</w:font>', dotAll: true).allMatches(read('word/fontTable.xml'))) {
      final family = RegExp(r'<w:family w:val="(\w+)"').firstMatch(m[2]!)?[1];
      final fixed = m[2]!.contains('<w:pitch w:val="fixed"');
      kinds[unescape(m[1]!)] = fixed || family == 'modern' ? FontClass.mono : (family == 'roman' ? FontClass.serif : FontClass.sans);
    }
  } else if (parts.containsKey('xl/workbook.xml')) {
    for (final m in RegExp(r'<(?:font|rPr)>(.*?)</(?:font|rPr)>', dotAll: true).allMatches('${read('xl/styles.xml')}${read('xl/sharedStrings.xml')}')) {
      final name = RegExp(r'<(?:name|rFont) val="([^"]*)"').firstMatch(m[1]!)?[1];
      add(name);
      final family = RegExp(r'<family val="(\d)"').firstMatch(m[1]!)?[1];
      if (name != null && family != null) kinds[unescape(name)] = family == '1' ? FontClass.serif : (family == '3' ? FontClass.mono : FontClass.sans);
    }
  } else if (parts.containsKey('ppt/presentation.xml')) {
    add(themeFont('major'));
    add(themeFont('minor'));
    for (final part in named(r'^ppt/(slides|slideLayouts|slideMasters)/[^/]*\.xml$')) {
      for (final m in RegExp(r'<a:latin ([^>]*?)/?>').allMatches(read(part))) {
        final name = attribute(m[1]!, 'typeface');
        add(name);
        final pitch = int.tryParse(attribute(m[1]!, 'pitchFamily') ?? '');
        if (name != null && pitch != null && pitch >> 4 > 0) {
          kinds[unescape(name)] = pitch >> 4 == 1 ? FontClass.serif : (pitch >> 4 == 3 ? FontClass.mono : FontClass.sans);
        }
      }
    }
  } else if (parts.containsKey('content.xml')) {
    final both = '${read('content.xml')}${read('styles.xml')}';
    final used = {for (final m in RegExp(r'style:font-name="([^"]*)"').allMatches(both)) m[1]!};
    for (final m in RegExp(r'<style:font-face ([^>]*?)/?>').allMatches(both)) {
      if (!used.contains(attribute(m[1]!, 'style:name'))) continue;
      final family = attribute(m[1]!, 'svg:font-family');
      if (family == null) continue;
      final name = unescape(family.split(',').first).replaceAll("'", '').trim();
      add(name);
      final generic = attribute(m[1]!, 'style:font-family-generic');
      if (generic != null) kinds[name] = generic == 'roman' ? FontClass.serif : (generic == 'modern' ? FontClass.mono : FontClass.sans);
    }
  }
  return {for (final n in names) n: kinds[n]};
}

/// Of a document's fonts, those that are not installed: each with what is
/// drawn instead.
class FontUse {
  const FontUse({this.matched = const {}, this.missing = const {}});

  /// Drawn with a font of the same widths.
  final Map<String, String> matched;

  /// Drawn with whatever stands in; lines may break elsewhere.
  final Map<String, String> missing;

  String? standIn(String name) => matched[name] ?? missing[name];

  /// The font list's line for [name].
  String label(String name) => standIn(name) == null
      ? name
      : '$name, shown with ${standIn(name)}${matched.containsKey(name) && nearWidths.contains(name.toLowerCase()) ? ', widths nearly the same' : ''}';

  String? get note => missing.isEmpty
      ? null
      : 'Not installed: ${missing.entries.map((e) => '${e.key} (shown with ${e.value})').join(', ')}. Text may break differently than in Word.';

  static FontUse of(Map<String, FontClass?> wanted, Set<String> installed, Map<FontClass, String> generic) {
    final here = {for (final f in installed) f.toLowerCase()};
    final matched = <String, String>{}, missing = <String, String>{};
    for (final MapEntry(key: name, value: kind) in wanted.entries) {
      if (here.contains(name.toLowerCase())) continue;
      final same = name.toLowerCase() == 'cambria math'
          ? mathsFonts.where((f) => here.contains(f.toLowerCase())).firstOrNull
          : sameWidths[name.toLowerCase()];
      if (same != null && here.contains(same.toLowerCase())) {
        matched[name] = same;
      } else {
        missing[name] = generic[kind ?? FontClass.sans]!;
      }
    }
    return FontUse(matched: matched, missing: missing);
  }

  /// Read from [file]; nothing for a format that cannot be looked into (the
  /// old binary ones, and a locked file).
  static Future<FontUse> read(File file) async {
    try {
      final parts = unzip(await file.readAsBytes());
      if (parts == null) return const FontUse();
      final wanted = documentFonts(parts);
      if (wanted.isEmpty) return const FontUse();
      // Asked as the boxed engine asks: the system's fontconfig and the
      // person's own font folder, whatever this session's variables say.
      final box = {'XDG_DATA_HOME': '$homeDir/.local/share', 'XDG_CONFIG_HOME': '/nonexistent'};
      final list = await Process.run('fc-list', [':', 'family'], environment: box);
      final installed = {for (final line in '${list.stdout}'.split('\n')) ...line.split(',')};
      final generic = <FontClass, String>{};
      for (final (kind, name) in const [(FontClass.serif, 'serif'), (FontClass.sans, 'sans-serif'), (FontClass.mono, 'monospace')]) {
        final r = await Process.run('fc-match', ['-f', '%{family[0]}', name], environment: box);
        generic[kind] = '${r.stdout}'.trim();
      }
      return FontUse.of(wanted, installed, generic);
    } on Exception {
      return const FontUse(); // a note is not worth failing to open over
    }
  }
}

/// Whether this note has not yet been shown for this document; it is from now
/// on. A document never saved has no name to remember it by.
bool firstTelling(String? path, String note) {
  if (path == null) return true;
  final file = File('$stateDir/fonts-told.json');
  var told = <String, Object?>{};
  try {
    told = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  } on Object {
    // None yet, or unreadable: start again.
  }
  if (told[path] == note) return false;
  told.remove(path);
  told[path] = note;
  while (told.length > 200) {
    told.remove(told.keys.first);
  }
  try {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(told));
  } on FileSystemException {
    // It will be said once more, no worse.
  }
  return true;
}
