// The workbook behind a chart. PowerPoint and Word edit a chart's numbers in a
// small .xlsx kept inside the file; LibreOffice writes the chart with its
// numbers only cached, and none. Here it is put back: the one the file was
// opened with where the chart still shows the same, else one made of the
// chart's own numbers. Anything not understood is left as LibreOffice wrote it.
import 'dart:typed_data';

import 'sheet_ops.dart';
import 'zip.dart';

const _packageType = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/package';
const _relationships = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _workbookType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// One run of numbers or words of a series, and where its reference stands.
class _Run {
  _Run(this.element, this.start, this.end, this.formula, this.values);
  final String element; // tx, cat, val, xVal, yVal, bubbleSize
  final int start, end; // of the words between <c:f> and </c:f>
  final String formula;
  final List<String?> values; // still escaped, as XML has them

  String get seen => '$element:${values.map((v) => v == null ? '' : double.tryParse(v) ?? v).join('\u0001')}';
}

/// The series' runs, or null for a chart this does not understand.
List<List<_Run>>? _series(String xml) {
  if (xml.contains('<c:multiLvlStrRef>') || xml.contains('<c:pivotSource>')) return null;
  final out = <List<_Run>>[];
  for (final ser in RegExp(r'<c:ser>.*?</c:ser>', dotAll: true).allMatches(xml)) {
    final runs = <_Run>[];
    final body = ser[0]!;
    for (final element in const ['tx', 'cat', 'xVal', 'val', 'yVal', 'bubbleSize']) {
      final found = RegExp('<c:$element>\\s*<c:(str|num)Ref>\\s*<c:f>([^<]*)</c:f>(.*?)</c:\\1Ref>\\s*</c:$element>', dotAll: true).firstMatch(body);
      if (found == null) continue;
      final cache = found[3]!;
      final count = int.tryParse(RegExp(r'<c:ptCount val="(\d+)"').firstMatch(cache)?[1] ?? '');
      if (count == null || count > 100000) return null;
      final values = List<String?>.filled(count, null);
      for (final p in RegExp(r'<c:pt idx="(\d+)"[^>]*>.*?<c:v>([^<]*)</c:v>', dotAll: true).allMatches(cache)) {
        final at = int.parse(p[1]!);
        if (at < count) values[at] = p[2];
      }
      final start = ser.start + found.start + found[0]!.indexOf('<c:f>') + 5;
      runs.add(_Run(element, start, start + found[2]!.length, found[2]!, values));
    }
    if (!runs.any((r) => r.element == 'val' || r.element == 'yVal')) return null;
    out.add(runs);
  }
  return out.isEmpty ? null : out;
}

String _seen(List<List<_Run>> series) => [for (final s in series) s.map((r) => r.seen).join('\u0002')].join('\u0003');

/// The workbook for [series] and, beside each run, the cells it now stands in.
(Uint8List, Map<_Run, String>) _workbook(List<List<_Run>> series) {
  // Each column: its heading and what stands under it.
  final columns = <(String?, List<String?>)>[];
  final where = <_Run, String>{};
  String? shared;
  var sharedAt = 0;
  for (final runs in series) {
    final name = runs.where((r) => r.element == 'tx').firstOrNull;
    for (final r in runs.where((r) => r.element == 'cat' || r.element == 'xVal')) {
      if (r.seen != shared) {
        shared = r.seen;
        sharedAt = columns.length;
        columns.add((null, r.values));
      }
      where[r] = 'Sheet1!\$${columnName(sharedAt + 1)}\$2:\$${columnName(sharedAt + 1)}\$${r.values.length + 1}';
    }
    var first = true;
    for (final r in runs.where((r) => r.element == 'val' || r.element == 'yVal' || r.element == 'bubbleSize')) {
      final letter = columnName(columns.length + 1);
      if (first && name != null) where[name] = 'Sheet1!\$$letter\$1';
      columns.add((first ? name?.values.firstOrNull : null, r.values));
      where[r] = 'Sheet1!\$$letter\$2:\$$letter\$${r.values.length + 1}';
      first = false;
    }
  }
  final rows = columns.fold(1, (n, c) => c.$2.length + 1 > n ? c.$2.length + 1 : n);
  final sheet = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>');
  for (var row = 0; row < rows; row++) {
    sheet.write('<row r="${row + 1}">');
    for (final (i, (heading, values)) in columns.indexed) {
      final v = row == 0 ? heading : (row - 1 < values.length ? values[row - 1] : null);
      if (v == null) continue;
      final at = '${columnName(i + 1)}${row + 1}';
      final number = row == 0 ? null : double.tryParse(v);
      sheet.write(number != null && number.isFinite
          ? '<c r="$at"><v>$v</v></c>'
          : '<c r="$at" t="inlineStr"><is><t xml:space="preserve">$v</t></is></c>');
    }
    sheet.write('</row>');
  }
  sheet.write('</sheetData></worksheet>');

  const head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
  const main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const office = 'application/vnd.openxmlformats-officedocument.spreadsheetml';
  final book = Zip()
    ..write('[Content_Types].xml',
        '$head<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="$office.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="$office.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="$office.styles+xml"/></Types>')
    ..write('_rels/.rels',
        '$head<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$_relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>')
    ..write('xl/workbook.xml', '$head<workbook xmlns="$main" xmlns:r="$_relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>')
    ..write('xl/_rels/workbook.xml.rels',
        '$head<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$_relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="$_relationships/styles" Target="styles.xml"/></Relationships>')
    ..write('xl/styles.xml',
        '$head<styleSheet xmlns="$main"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>')
    ..write('xl/worksheets/sheet1.xml', sheet.toString());
  return (book.bytes(), where);
}

/// A part's relationships: id to (type, target), the target from the root.
Map<String, (String, String)> _rels(Zip zip, String part) {
  final slash = part.lastIndexOf('/');
  final xml = zip.text('${part.substring(0, slash)}/_rels/${part.substring(slash + 1)}.rels') ?? '';
  String? attribute(String tag, String name) => RegExp('\\s$name="([^"]*)"').firstMatch(tag)?[1];
  return {
    for (final m in RegExp(r'<Relationship [^>]*>').allMatches(xml))
      if (attribute(m[0]!, 'TargetMode') != 'External')
        attribute(m[0]!, 'Id') ?? '': (attribute(m[0]!, 'Type') ?? '', Uri.parse(part).resolve(attribute(m[0]!, 'Target') ?? '').path.replaceFirst(RegExp('^/'), '')),
  };
}

final _chartPart = RegExp(r'^(ppt|word)/charts/chart\d+\.xml$');

/// [saved] with a workbook behind each of its charts, or null if nothing is to
/// be added. [original] is the file it was opened from.
Uint8List? keepChartData(Uint8List saved, [Uint8List? original]) {
  final zip = Zip.read(saved);
  if (zip == null) return null;
  final charts = zip.names.where(_chartPart.hasMatch).toList()..sort();
  if (charts.isEmpty) return null;

  // What the original's charts showed, and the workbooks they had.
  final had = <String, List<(List<String>, Uint8List)>>{};
  final old = original == null ? null : Zip.read(original);
  for (final part in old?.names.where(_chartPart.hasMatch).toList() ?? const <String>[]) {
    final xml = old!.text(part) ?? '';
    final id = RegExp(r'<c:externalData r:id="([^"]*)"').firstMatch(xml)?[1];
    final target = _rels(old, part)[id];
    final series = _series(xml);
    // A workbook only: one with macros is never carried on.
    if (target == null || series == null || !target.$2.endsWith('.xlsx')) continue;
    final book = old.data(target.$2);
    if (book == null || (Zip.read(book)?.names.any((n) => n.contains('vbaProject')) ?? true)) continue;
    (had[_seen(series)] ??= []).add(([for (final s in series) for (final r in s) r.formula], book));
  }

  var number = 0, added = false;
  for (final part in charts) {
    var xml = zip.text(part)!;
    final series = _series(xml);
    if (series == null) continue;
    final runs = [for (final s in series) ...s];
    // A text's workbook LibreOffice carries over itself, but with the chart's
    // references in its own words, and whether or not the numbers still hold.
    final linked = RegExp(r'<c:externalData r:id="([^"]*)"').firstMatch(xml)?[1];
    if (linked != null && runs.every((r) => r.formula.contains('!'))) continue;
    final carried = linked == null ? null : _rels(zip, part)[linked];
    if (linked != null && (carried == null || !zip.has(carried.$2))) continue;
    final kept = had[_seen(series)];
    final Uint8List book;
    final List<String> formulas;
    if (kept != null && kept.isNotEmpty && kept.first.$1.length == runs.length) {
      (formulas, book) = kept.removeAt(0);
    } else {
      final made = _workbook(series);
      book = made.$1;
      formulas = [for (final r in runs) made.$2[r] ?? r.formula];
    }
    // From the end, so that what stands before keeps its place.
    final order = List.generate(runs.length, (i) => i)..sort((a, b) => runs[b].start - runs[a].start);
    for (final i in order) {
      xml = xml.replaceRange(runs[i].start, runs[i].end, formulas[i]);
    }

    if (carried != null) {
      zip
        ..write(part, xml)
        ..put(carried.$2, book);
      added = true;
      continue;
    }

    final folder = part.substring(0, part.indexOf('/'));
    String name;
    do {
      name = 'Microsoft_Excel_Worksheet${++number}.xlsx';
    } while (zip.has('$folder/embeddings/$name'));
    final rels = 'charts/_rels/${part.substring(part.lastIndexOf('/') + 1)}.rels';
    var links = zip.text('$folder/$rels') ??
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"></Relationships>';
    var id = 1;
    while (links.contains('Id="rId$id"')) {
      id++;
    }
    final link = '<Relationship Id="rId$id" Type="$_packageType" Target="../embeddings/$name"/>';
    links = links.contains('</Relationships>') ? links.replaceFirst('</Relationships>', '$link</Relationships>') : links.replaceFirst(RegExp(r'<Relationships([^>]*)/>'), '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">$link</Relationships>');

    // Its place in the schema: after the chart and its looks, before the rest.
    final after = xml.lastIndexOf('</c:chart>');
    if (after < 0 || !xml.contains('</c:chartSpace>')) continue;
    var at = -1;
    for (final next in const ['<c:printSettings', '<c:userShapes', '<c:extLst', '</c:chartSpace>']) {
      at = xml.indexOf(next, after);
      if (at >= 0) break;
    }
    xml = xml.replaceRange(at, at, '<c:externalData r:id="rId$id"><c:autoUpdate val="0"/></c:externalData>');
    if (!xml.contains('xmlns:r=')) xml = xml.replaceFirst('<c:chartSpace', '<c:chartSpace xmlns:r="$_relationships"');

    zip
      ..write(part, xml)
      ..write('$folder/$rels', links)
      ..put('$folder/embeddings/$name', book);
    added = true;
  }
  if (!added) return null;
  final types = zip.text('[Content_Types].xml');
  if (types == null) return null;
  if (!types.contains('Extension="xlsx"')) {
    zip.write('[Content_Types].xml', types.replaceFirst('</Types>', '<Default Extension="xlsx" ContentType="$_workbookType"/></Types>'));
  }
  return zip.bytes();
}
