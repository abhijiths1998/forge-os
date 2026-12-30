// Mail merge: a .docx with MERGEFIELDs and a table of values (CSV) become one
// document with a copy of the letter for every row, each on a new page. The
// letter itself is not touched; the merged file is written beside and moved
// into place.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'fidelity.dart';

/// The rows of a CSV file: commas, or semicolons or tabs if the first line has
/// those instead; quotes as spreadsheets write them.
List<List<String>> parseCsv(String text) {
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final first = text.split('\n').first;
  final by = first.contains(',') ? ',' : (first.contains(';') ? ';' : (first.contains('\t') ? '\t' : ','));
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  void endCell() {
    row.add(cell.toString());
    cell.clear();
  }

  void endRow() {
    endCell();
    if (row.any((c) => c.isNotEmpty)) rows.add(row);
    row = [];
  }

  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c != '"') {
        cell.write(c);
      } else if (i + 1 < text.length && text[i + 1] == '"') {
        cell.write('"');
        i++;
      } else {
        quoted = false;
      }
    } else if (c == '"' && cell.isEmpty) {
      quoted = true;
    } else if (c == by) {
      endCell();
    } else if (c == '\n') {
      endRow();
    } else if (c != '\r') {
      cell.write(c);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) endRow();
  return rows;
}

String _escape(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

final _run = RegExp(r'<w:r(?: [^>]*)?>.*?</w:r>|<w:r(?: [^>]*)?/>', dotAll: true);

/// The name in `MERGEFIELD "First name" \* MERGEFORMAT`.
String? _fieldName(String instruction) {
  final m = RegExp(r'^\s*MERGEFIELD\s+(?:"([^"]*)"|(\S+))').firstMatch(instruction);
  return m == null ? null : m[1] ?? m[2];
}

String _value(String name, Map<String, String> row) => row[name.toLowerCase()] ?? '«$name»';

String _textRun(String run, String value) {
  final look = RegExp(r'<w:rPr>.*?</w:rPr>|<w:rPr/>', dotAll: true).firstMatch(run)?[0] ?? '';
  final lines = value.replaceAll('\r', '').split('\n');
  return '<w:r>$look${[for (final l in lines) '<w:t xml:space="preserve">${_escape(l)}</w:t>'].join('<w:br/>')}</w:r>';
}

/// [xml] with every merge field replaced by its value from [row] (names in
/// small letters).
String fillFields(String xml, Map<String, String> row) {
  xml = xml.replaceAllMapped(RegExp(r'<w:fldSimple w:instr="([^"]*)"\s*>(.*?)</w:fldSimple>', dotAll: true), (m) {
    final name = _fieldName(unescapeXml(m[1]!));
    return name == null ? m[0]! : _textRun(m[2]!, _value(name, row));
  });
  // A field written out: runs from "begin" to "end".
  final runs = _run.allMatches(xml).toList();
  final out = StringBuffer();
  var done = 0;
  for (var i = 0; i < runs.length; i++) {
    if (!runs[i][0]!.contains('w:fldCharType="begin"')) continue;
    final instruction = StringBuffer();
    var j = i + 1, shown = '', past = false;
    for (; j < runs.length; j++) {
      final r = runs[j][0]!;
      if (r.contains('w:fldCharType="end"') || r.contains('w:fldCharType="begin"')) break;
      if (r.contains('w:fldCharType="separate"')) past = true;
      final t = RegExp(r'<w:instrText(?: [^>]*)?>([^<]*)</w:instrText>').firstMatch(r);
      if (t != null) instruction.write(unescapeXml(t[1]!));
      if (past && shown.isEmpty && r.contains('<w:t')) shown = r;
    }
    if (j >= runs.length || !runs[j][0]!.contains('w:fldCharType="end"')) continue;
    final name = _fieldName(instruction.toString());
    if (name == null) continue;
    out
      ..write(xml.substring(done, runs[i].start))
      ..write(_textRun(shown, _value(name, row)));
    done = runs[j].end;
    i = j;
  }
  out.write(xml.substring(done));
  return out.toString();
}

String unescapeXml(String s) => s.replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&');

/// The letter [docx] filled in once per row of [table] (the first row names
/// the fields). Throws a sentence.
Uint8List mailMerge(Uint8List docx, List<List<String>> table) {
  if (table.length < 2) throw const FormatException('The list needs a row of names and at least one row under it.');
  if (table.length > 2001) throw const FormatException('The list is too long: at most 2000 rows.');
  final parts = unzip(docx);
  final body = parts?['word/document.xml'];
  if (parts == null || body == null) throw const FormatException('This document could not be read.');
  final xml = utf8.decode(body);
  final start = xml.indexOf('<w:body>') + 8;
  var end = xml.lastIndexOf('<w:sectPr');
  if (end < start) end = xml.lastIndexOf('</w:body>');
  if (start < 8 || end < start) throw const FormatException('This document could not be read.');
  final letter = xml.substring(start, end);
  if (!letter.contains('MERGEFIELD')) throw const FormatException('The letter has no merge fields yet.');
  const page = '<w:p><w:r><w:br w:type="page"/></w:r></w:p>';
  final names = [for (final n in table.first) n.trim().toLowerCase()];
  final merged = StringBuffer(xml.substring(0, start));
  for (var i = 1; i < table.length; i++) {
    final row = {for (var j = 0; j < names.length; j++) names[j]: j < table[i].length ? table[i][j] : ''};
    var copy = fillFields(letter, row);
    // A bookmark's name is once in a document.
    if (i > 1) copy = copy.replaceAll(RegExp(r'<w:bookmark(Start|End) [^>]*/>'), '');
    if (i > 1) merged.write(page);
    merged.write(copy);
  }
  merged.write(xml.substring(end));
  parts['word/document.xml'] = Uint8List.fromList(utf8.encode(merged.toString()));
  return zipParts(parts);
}

/// A zip of [parts].
Uint8List zipParts(Map<String, Uint8List> parts) {
  final table = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });
  int crc(List<int> data) {
    var c = 0xffffffff;
    for (final b in data) {
      c = table[(c ^ b) & 0xff] ^ (c >> 8);
    }
    return c ^ 0xffffffff;
  }

  List<int> le(int v, int n) => [for (var i = 0; i < n; i++) (v >> (8 * i)) & 0xff];
  final out = BytesBuilder(), list = BytesBuilder();
  final deflate = ZLibEncoder(raw: true);
  for (final MapEntry(key: name, value: data) in parts.entries) {
    final packed = deflate.convert(data);
    final n = utf8.encode(name), at = out.length;
    final common = [...le(20, 2), ...le(0x800, 2), ...le(8, 2), ...le(0x210000, 4), ...le(crc(data), 4), ...le(packed.length, 4), ...le(data.length, 4), ...le(n.length, 2), ...le(0, 2)];
    out
      ..add(le(0x04034b50, 4))
      ..add(common)
      ..add(n)
      ..add(packed);
    list
      ..add(le(0x02014b50, 4))
      ..add(le(20, 2))
      ..add(common)
      ..add(le(0, 2))
      ..add(le(0, 2))
      ..add(le(0, 2))
      ..add(le(0, 4))
      ..add(le(at, 4))
      ..add(n);
  }
  final at = out.length, size = list.length;
  out
    ..add(list.takeBytes())
    ..add([...le(0x06054b50, 4), ...le(0, 4), ...le(parts.length, 2), ...le(parts.length, 2), ...le(size, 4), ...le(at, 4), ...le(0, 2)]);
  return out.takeBytes();
}
