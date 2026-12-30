// A chart saved for Office carries the workbook its numbers are edited in.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/chart_data.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/sheet_uno.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import 'faults_test.dart' show go, noEngine, pause, spec, type;

/// Every part of [bytes] that names another, checked as Office would: each
/// relationship leads to a part, each embedding has a type.
void sound(Uint8List bytes) {
  final zip = Zip.read(bytes)!;
  final types = zip.text('[Content_Types].xml')!;
  final charts = zip.names.where((n) => RegExp(r'^(ppt|word)/charts/chart\d+\.xml$').hasMatch(n)).toList();
  expect(charts, isNotEmpty);
  for (final chart in charts) {
    final xml = zip.text(chart)!;
    final id = RegExp(r'<c:externalData r:id="([^"]+)"(?:/>|><c:autoUpdate val="0"/></c:externalData>)').firstMatch(xml);
    expect(id, isNotNull, reason: chart);
    expect(xml, contains('xmlns:r='));
    // chart, spPr, txPr, externalData, printSettings, userShapes: in order.
    expect(id!.start, greaterThan(xml.lastIndexOf('</c:chart>')));
    for (final before in ['<c:printSettings', '<c:userShapes']) {
      if (xml.contains(before)) expect(xml.indexOf(before), greaterThanOrEqualTo(id.end));
    }
    expect(xml.lastIndexOf('<c:txPr>'), lessThan(id.start));
    final folder = chart.substring(0, chart.lastIndexOf('/'));
    final rels = zip.text('$folder/_rels/${chart.split('/').last}.rels')!;
    final link = RegExp('<Relationship [^>]*Id="${id[1]}"[^>]*>').firstMatch(rels)?[0] ?? '';
    final target = RegExp('Target="../embeddings/([^"]+\\.xlsx)"').firstMatch(link);
    expect(target, isNotNull, reason: rels);
    final book = Zip.read(zip.data('${chart.split('/').first}/embeddings/${target![1]}')!)!;
    final sheet = book.text('xl/worksheets/sheet1.xml')!;
    // Every reference of the chart is to cells the workbook has.
    for (final f in RegExp(r'<c:f>([^<]*)</c:f>').allMatches(xml)) {
      final cell = RegExp(r'^Sheet1!\$([A-Z]+)\$(\d+)').firstMatch(f[1]!);
      expect(cell, isNotNull, reason: f[1]);
      expect(sheet, contains('<c r="${cell![1]}'), reason: f[1]);
    }
  }
  expect(types, contains('Extension="xlsx"'));
}

const _chart = '<?xml version="1.0" encoding="UTF-8"?><c:chartSpace xmlns:c="c" xmlns:a="a" xmlns:r="r"><c:chart><c:plotArea><c:barChart>'
    '<c:ser><c:idx val="0"/><c:order val="0"/><c:tx><c:strRef><c:f>label 0</c:f><c:strCache><c:ptCount val="1"/><c:pt idx="0"><c:v>Cats &amp; dogs</c:v></c:pt></c:strCache></c:strRef></c:tx>'
    '<c:cat><c:strRef><c:f>categories</c:f><c:strCache><c:ptCount val="2"/><c:pt idx="0"><c:v>a</c:v></c:pt><c:pt idx="1"><c:v>b</c:v></c:pt></c:strCache></c:strRef></c:cat>'
    '<c:val><c:numRef><c:f>0</c:f><c:numCache><c:formatCode>General</c:formatCode><c:ptCount val="2"/><c:pt idx="1"><c:v>4.5</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>'
    '</c:barChart></c:plotArea></c:chart><c:txPr></c:txPr><c:printSettings/></c:chartSpace>';

Uint8List _file() => (Zip()
      ..write('[Content_Types].xml', '<Types></Types>')
      ..write('ppt/charts/chart1.xml', _chart))
    .bytes();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a chart is given a workbook, and the original\'s while it shows the same', () {
    final made = keepChartData(_file())!;
    sound(made);
    final zip = Zip.read(made)!;
    final sheet = Zip.read(zip.data('ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx')!)!.text('xl/worksheets/sheet1.xml')!;
    expect(sheet, contains('<c r="B1" t="inlineStr"><is><t xml:space="preserve">Cats &amp; dogs</t></is></c>'));
    expect(sheet, contains('<c r="B3"><v>4.5</v></c>'));
    expect(zip.text('ppt/charts/chart1.xml'), contains(r'<c:f>Sheet1!$B$2:$B$3</c:f>'));
    expect(keepChartData(made), isNull); // it has one already

    // The original's own workbook, with all else it holds, comes back.
    final own = (Zip.read(zip.data('ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx')!)!..write('xl/worksheets/sheet2.xml', '<mine/>')).bytes();
    final original = (zip..put('ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx', own)).bytes();
    final again = Zip.read(keepChartData(_file(), original)!)!;
    expect(Zip.read(again.data('ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx')!)!.has('xl/worksheets/sheet2.xml'), isTrue);
    // Not once the numbers differ.
    final changed = (Zip()
          ..write('[Content_Types].xml', '<Types></Types>')
          ..write('ppt/charts/chart1.xml', _chart.replaceFirst('4.5', '9')))
        .bytes();
    final fresh = Zip.read(keepChartData(changed, original)!)!;
    expect(Zip.read(fresh.data('ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx')!)!.has('xl/worksheets/sheet2.xml'), isFalse);
  });

  test('charts in a presentation and a text are saved with their data, and open again', skip: noEngine, () async {
    final dir = Directory.systemTemp.createTempSync('chart-');
    for (final (kind, ext) in [(DocKind.slides, 'pptx'), (DocKind.text, 'docx')]) {
      var s = await DocSession.open(spec, kind: kind);
      await pause(1500);
      s.run('.uno:InsertObjectChart');
      await pause(2500);
      for (var i = 0; i < 2; i++) {
        s.engine.key(0, 0, 1281);
        s.engine.key(1, 0, 1281);
        await pause(500);
      }
      final file = '${dir.path}/c.$ext';
      expect(await s.save(file), isNull);
      sound(File(file).readAsBytesSync());
      await s.close();

      s = await DocSession.open(spec, source: file);
      await pause(1500);
      final again = '${dir.path}/again.$ext';
      expect(await s.save(again), isNull);
      sound(File(again).readAsBytesSync());
      expect((await s.losses ?? []).where((l) => l.contains('chart')), isEmpty);
      await s.close();
    }
    dir.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a chart is not cut in two on paper, a wide sheet can be fitted, and neither stays', skip: noEngine, () async {
    final s = await DocSession.open(spec, kind: DocKind.sheet);
    await pause();
    Future<List<Object?>> breaks() async => s.engine.api([
          {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'},
          {'call': ['sheet', 'getColumnPageBreaks'], 'let': 'c'},
          {'out': {r'$ref': 'c'}},
          {'call': ['doc', 'isModified'], 'let': 'm'},
          {'out': {r'$ref': 'm'}},
        ]);
    await go(s, 'A1');
    await type(s, 'Item\tAmount\nRent\t1800\nPower\t140\n');
    await go(s, 'A1');
    await s.engine.api([
      {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'},
      {'call': ['sheet', 'getCellRangeByName', 'A1:B3'], 'let': 'r'},
      {'call': ['controller', 'select', {r'$ref': 'r'}]},
    ]);
    s.run('.uno:InsertObjectChart');
    await pause(2000);
    s.engine.key(0, 0, 1281);
    s.engine.key(1, 0, 1281);
    await pause();
    await placeChart(s.engine);
    final before = await breaks();
    final restore = await layoutForPrint(s.engine);
    final during = await breaks();
    // ignore: avoid_print
    print('${(before.first as List).take(3)} -> ${(during.first as List).take(3)}');
    expect(await tooWide(s.engine), isTrue);
    await restore();
    expect((await breaks()).toString(), before.toString());
    final fitted = await layoutForPrint(s.engine, fit: true);
    expect(await tooWide(s.engine), isFalse);
    await fitted();
    expect((await breaks()).toString(), before.toString());
    final pdf = '${s.recovery.directory.path}/out.pdf';
    expect(await s.exportPdf(pdf), isNull);
    expect(File(pdf).lengthSync(), greaterThan(1000));
    await s.close();
  });
}
