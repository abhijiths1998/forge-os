// Date and time field codes in a .docx. LibreOffice writes them back in its
// own format language (d\ MMMM, 'quoted' commas, H beside am/pm), which Word
// shows with the backslashes in. Where a field is the one that came in, its
// code is put back as it was; a new one is written Word's way.
import 'dart:io';

import 'cells.dart';
import 'zip.dart';

final _dated = RegExp(r'^\s*(DATE|TIME|CREATEDATE|SAVEDATE|PRINTDATE)\b', caseSensitive: false);
final _text = RegExp(r'^word/(document|header\d*|footer\d*|footnotes|endnotes)\.xml$');
final _instruction = RegExp(r'(<w:instrText[^>]*>)([^<]*)(</w:instrText>)|(<w:fldSimple [^>]*?w:instr=")([^"]*)(")');

/// What two writings of one field have in common.
String _same(String code) => code.replaceAll(RegExp(r'''[\\'"\s]|@|MERGEFORMAT|\*''', caseSensitive: false), '').toLowerCase();

/// [code] as Word writes it: no backslashes inside the date picture, and a
/// 12-hour clock where it says am or pm.
String wordCode(String code) => code.replaceFirstMapped(RegExp(r'\\@\s*"([^"]*)"'), (m) {
      var picture = m[1]!.replaceAllMapped(RegExp(r'\\(.)'), (e) => e[1]!);
      if (RegExp('am/pm', caseSensitive: false).hasMatch(picture)) picture = picture.replaceAll('H', 'h');
      return '\\@ "$picture"';
    });

/// The date and time codes of a .docx, whole even where split between runs.
List<String> dateCodes(File docx) {
  final zip = Zip.read(docx.readAsBytesSync());
  if (zip == null) return const [];
  final out = <String>[];
  final token = RegExp(r'<w:fldChar [^>]*?w:fldCharType="(\w+)"|<w:instrText[^>]*>([^<]*)<|<w:fldSimple [^>]*?w:instr="([^"]*)"');
  for (final name in zip.names.where(_text.hasMatch)) {
    final open = <StringBuffer?>[];
    for (final m in token.allMatches(zip.text(name)!)) {
      if (m[1] == 'begin') {
        open.add(StringBuffer());
      } else if (m[1] == 'separate' || m[1] == 'end') {
        if (open.isNotEmpty && open.last != null) {
          out.add(open.last.toString());
          open.last = null;
        }
        if (m[1] == 'end' && open.isNotEmpty) open.removeLast();
      } else if (m[2] != null) {
        if (open.isNotEmpty) open.last?.write(unescape(m[2]!));
      } else {
        out.add(unescape(m[3]!));
      }
    }
  }
  return out.where(_dated.hasMatch).toList();
}

String _escape(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

/// Mends the date fields of [saved]; [before] are the codes that came in.
void keepDateCodes(File saved, List<String> before) {
  final zip = Zip.read(saved.readAsBytesSync());
  if (zip == null) return;
  final was = {for (final c in before) _same(c): c};
  var changed = false;
  for (final name in zip.names.where(_text.hasMatch).toList()) {
    final xml = zip.text(name)!;
    final mended = xml.replaceAllMapped(_instruction, (m) {
      final code = unescape(m[2] ?? m[5]!);
      if (!_dated.hasMatch(code)) return m[0]!;
      final now = was[_same(code)] ?? wordCode(code);
      return now == code ? m[0]! : '${m[1] ?? m[4]}${_escape(now)}${m[3] ?? m[6]}';
    });
    if (mended != xml) {
      zip.write(name, mended);
      changed = true;
    }
  }
  if (changed) saved.writeAsBytesSync(zip.bytes());
}
