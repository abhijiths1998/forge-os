// A table's lines in the theme's colours. LibreOffice draws and writes them as
// plain colours only, so a table whose lines follow the theme says so in its
// name, which the file keeps, and the saved file's lines in one of the theme's
// colours are written as that colour's name. PowerPoint then recolours them
// with the theme; here deck_session.dart does.
import 'zip.dart';

/// How such a table's name begins.
const themedTable = 'Themed table';

/// A theme's colours in the order of its file; a table's line in one of them
/// is written by its name, the first where two are the same.
const themeSlots = ['dk1', 'lt1', 'dk2', 'lt2', 'accent1', 'accent2', 'accent3', 'accent4', 'accent5', 'accent6'];

final _frame = RegExp(r'<p:graphicFrame>.*?</p:graphicFrame>', dotAll: true);
final _name = RegExp(r'(<p:cNvPr\b[^>]*?\sname=")([^"]*)"');

/// The part [of] that [part] leads to with a relation of the kind [type].
String? _related(Zip zip, String part, String type) {
  final cut = part.lastIndexOf('/');
  final rels = zip.text('${part.substring(0, cut)}/_rels/${part.substring(cut + 1)}.rels') ?? '';
  final target = RegExp('<Relationship [^>]*>')
      .allMatches(rels)
      .map((m) => m[0]!)
      .where((tag) => tag.contains('/relationships/$type"'))
      .map((tag) => RegExp(r'\sTarget="([^"]*)"').firstMatch(tag)?[1])
      .firstOrNull;
  if (target == null) return null;
  return target.startsWith('/') ? target.substring(1) : Uri.parse(part).resolve(target).path;
}

/// The colours of the theme [slide] is drawn with, as "RRGGBB" to its name.
Map<String, String> _colours(Zip zip, String slide) {
  final layout = _related(zip, slide, 'slideLayout');
  final master = layout == null ? null : _related(zip, layout, 'slideMaster');
  final theme = master == null ? null : _related(zip, master, 'theme');
  final xml = theme == null ? null : zip.text(theme);
  final out = <String, String>{};
  if (xml == null) return out;
  for (final slot in themeSlots) {
    final colour = RegExp('<a:$slot>\\s*<a:(?:srgbClr val|sysClr [^>]*?lastClr)="([0-9A-Fa-f]{6})"').firstMatch(xml)?[1];
    if (colour != null) out.putIfAbsent(colour.toUpperCase(), () => slot);
  }
  return out;
}

/// Writes the lines of [slide]'s themed tables as theme colours.
void themeTableLines(Zip zip, String slide) {
  final xml = zip.text(slide);
  if (xml == null || !xml.contains('name="$themedTable')) return;
  final colours = _colours(zip, slide);
  final line = RegExp(r'(<a:ln[LRTB]\b[^>]*>\s*<a:solidFill>\s*)<a:srgbClr val="([0-9A-Fa-f]{6})"\s*(?:/>|>\s*</a:srgbClr>)');
  final made = xml.replaceAllMapped(_frame, (frame) {
    if (!(_name.firstMatch(frame[0]!)?[2] ?? '').startsWith(themedTable)) return frame[0]!;
    return frame[0]!.replaceAllMapped(line, (m) {
      final slot = colours[m[2]!.toUpperCase()];
      return slot == null ? m[0]! : '${m[1]}<a:schemeClr val="$slot"/>';
    });
  });
  if (made != xml) zip.write(slide, made);
}

/// Names the tables of an opened file whose lines already are theme colours
/// (PowerPoint's own, or saved here before), so that they stay so.
void markThemedTables(Zip zip, String slide) {
  final xml = zip.text(slide);
  if (xml == null) return;
  // Not one made lighter or darker: that could not be written back.
  final themed = RegExp(r'<a:ln[LRTB]\b[^>]*>\s*<a:solidFill>\s*<a:schemeClr val="\w+"\s*(?:/>|>\s*</a:schemeClr>)');
  final made = xml.replaceAllMapped(_frame, (frame) {
    if (!themed.hasMatch(frame[0]!)) return frame[0]!;
    return frame[0]!.replaceFirstMapped(_name, (m) => m[2]!.startsWith(themedTable) ? m[0]! : '${m[1]}$themedTable ${m[2]}"');
  });
  if (made != xml) zip.write(slide, made);
}
