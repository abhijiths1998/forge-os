// What is put on a slide takes the presentation theme's colours, and the file
// names them as the theme's (schemeClr), so that a change of theme, here or in
// PowerPoint, recolours it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/table_theme.dart';
import 'package:foundry/doc/themes.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';
import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> wait([int ms = 1500]) => Future<void>.delayed(Duration(milliseconds: ms));

/// The first slide of the file at [path].
String slide(String path) {
  final zip = Zip.read(File(path).readAsBytesSync())!;
  return zip.text(zip.slides().first)!;
}

/// The colours the shape of the geometry [preset] is filled and outlined with.
List<String?> shapeColours(String path, String preset) {
  final sp = slide(path).split('</p:sp>').lastWhere((s) => s.contains('prst="$preset"') && !s.contains('<p:ph') && !s.contains('txBox="1"'));
  final spPr = sp.substring(sp.indexOf('<p:spPr>'), sp.indexOf('</p:spPr>'));
  final [fill, line] = [spPr.split('<a:ln').first, spPr.substring(spPr.indexOf('<a:ln'))];
  return [for (final part in [fill, line]) RegExp(r'<a:(schemeClr|srgbClr) val="(\w+)"').firstMatch(part)?.groups([1, 2]).join(' ')];
}

/// Every colour the table's lines are written with.
Set<String> lineColours(String path) => {
      for (final line in RegExp(r'<a:ln[LRTB]\b.*?</a:ln[LRTB]>', dotAll: true).allMatches(slide(path)))
        ?RegExp(r'<a:(schemeClr|srgbClr) val="(\w+)"').firstMatch(line[0]!)?.groups([1, 2]).join(' '),
    };

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-colours');
  tearDownAll(() => dir.deleteSync(recursive: true));
  final spec = EngineSpec(binary: binary.absolute.path);

  /// The colour of the top line of the first cell of the table on the slide.
  Future<int> topLine(DocSession s) async {
    for (var n = (await s.slideShapes()).length - 1; n >= 0; n--) {
      if (!(await s.slideShapes())[n].endsWith('TableShape')) continue;
      final line = (await s.api([
        {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
        {'call': ['page', 'getByIndex', n], 'let': 'shape'},
        {'get': ['shape', 'Model'], 'let': 'table'},
        {'call': ['table', 'getCellByPosition', 0, 0], 'let': 'cell'},
        {'get': ['cell', 'TopBorder'], 'let': 'line'},
        {'out': {r'$ref': 'line'}},
      ])).single as Map;
      return line['Color'] as int;
    }
    fail('no table on the slide');
  }

  test('new shapes and table lines name the theme\'s colours, saved, reopened and recoloured', () async {
    var s = await DocSession.open(spec, kind: DocKind.slides);
    try {
      await wait(2500);
      await s.insertShape('.uno:BasicShapes.rectangle');
      await s.insertShape('.uno:BasicShapes.ellipse');
      await s.insertTable(2, 2);
      await wait();
      final to = '${dir.path}/plain.pptx';
      expect(await s.save(to), isNull);
      expect(shapeColours(to, 'rect'), ['schemeClr accent1', 'schemeClr accent1']);
      expect(shapeColours(to, 'ellipse'), ['schemeClr accent1', 'schemeClr accent1']);
      expect(lineColours(to), {'schemeClr dk1'});
      File(to).copySync('${dir.path}/kept.pptx');

      // Opened again, they are still the theme's, and follow another one.
      await s.close();
      s = await DocSession.open(spec, source: to);
      await wait(2500);
      final theme = slideThemes['Paper']!;
      await s.applyTheme('Paper');
      await wait();
      expect(await topLine(s), theme.body);
      await s.stepBack();
      await wait();
      expect(await topLine(s), 0);
      await s.stepBack(redo: true);
      await wait();
      expect(await topLine(s), theme.body);
      final again = '${dir.path}/paper.pptx';
      expect(await s.save(again), isNull);
      expect(lineColours(again), {'schemeClr dk1'});
      expect(shapeColours(again, 'rect'), ['schemeClr accent1', 'schemeClr accent1']);
      expect(Zip.read(File(again).readAsBytesSync())!.text('ppt/theme/theme1.xml'), contains('<a:dk1><a:srgbClr val="3A3128"/>'));

      // The borders chosen anew are the theme's too.
      await s.insertTable(2, 2);
      await wait();
      await s.tableBorders('All');
      await wait();
      expect(await s.save(again), isNull);
      expect(lineColours(again), {'schemeClr dk1'});
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 4)));

  /// What the shape on top is filled and outlined with, as shown.
  Future<List<int>> shown(DocSession s) async {
    final n = (await s.slideShapes()).length - 1;
    return (await s.api([
      {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
      {'call': ['page', 'getByIndex', n], 'let': 'shape'},
      {'get': ['shape', 'FillColor'], 'let': 'fill'},
      {'get': ['shape', 'LineColor'], 'let': 'line'},
      {'out': {r'$ref': 'fill'}},
      {'out': {r'$ref': 'line'}},
    ])).cast<int>();
  }

  // LibreOffice's own style names accent1 but shows its green on any deck.
  test('in a PowerPoint file a new shape shows and names that theme\'s colours, and one Undo takes it away', () async {
    pptx('${dir.path}/from.pptx');
    final s = await DocSession.open(spec, source: '${dir.path}/from.pptx');
    try {
      await wait(3000);
      final before = (await s.slideShapes()).length;
      await s.insertShape('.uno:BasicShapes.rectangle');
      await wait();
      expect(await shown(s), [0x4f81bd, 0x4f81bd]);
      await s.stepBack();
      await wait();
      expect((await s.slideShapes()).length, before);
      await s.stepBack(redo: true);
      await wait();
      expect(await shown(s), [0x4f81bd, 0x4f81bd]);
      final to = '${dir.path}/from-out.pptx';
      expect(await s.save(to), isNull);
      expect(shapeColours(to, 'rect'), ['schemeClr accent1', 'schemeClr accent1']);
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('words typed in a new shape are in the theme\'s light colour, by name', () async {
    final s = await DocSession.open(spec, kind: DocKind.slides);
    try {
      await wait(2500);
      await s.insertShape('.uno:BasicShapes.rectangle');
      await wait();
      // Into it as a person does: picked, F2, and the keys.
      final n = (await s.slideShapes()).length - 1;
      await s.api([
        {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
        {'call': ['page', 'getByIndex', n], 'let': 'shape'},
        {'call': ['controller', 'select', {r'$ref': 'shape'}]},
      ]);
      s.engine.key(0, 0, 769);
      s.engine.key(1, 0, 769);
      await wait();
      for (final c in 'Asha'.codeUnits) {
        s.engine.key(0, c, 0);
        s.engine.key(1, c, 0);
      }
      await wait();
      final to = '${dir.path}/words.pptx';
      expect(await s.save(to), isNull);
      final run = RegExp(r'<a:r>.*?<a:t>Asha</a:t>', dotAll: true).firstMatch(slide(to))![0]!;
      expect(run, contains('schemeClr val="lt1"'));
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('a shape drawn on the master slide follows a theme at once, and Undo and Redo', () async {
    final file = File('${dir.path}/swiss.pptx')..writeAsBytesSync(File('templates/swiss.pptx').readAsBytesSync());
    final s = await DocSession.open(spec, source: file.path);
    // Of all that is drawn on the masters, the title's big circle too.
    Future<List<int>> fills() async {
      const pages = {'call': ['doc', 'getMasterPages'], 'let': 'pages'};
      Future<int> count(List<Map<String, Object?>> of, String what) async =>
          (await s.api([...of, {'call': [what, 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
      final all = <int>[];
      for (var m = 0, masters = await count([pages], 'pages'); m < masters; m++) {
        final page = [pages, {'call': ['pages', 'getByIndex', m], 'let': 'page'}];
        for (var n = 0, shapes = await count(page, 'page'); n < shapes; n++) {
          all.add((await s.api([...page, {'call': ['page', 'getByIndex', n], 'let': 'shape'}, {'get': ['shape', 'FillColor'], 'let': 'f'}, {'out': {r'$ref': 'f'}}])).single as int);
        }
      }
      return all;
    }

    try {
      await wait(2500);
      const red = 0xe6231e;
      final before = await fills(), accent = slideThemes['Forest']!.scheme[4];
      expect(before.first, red);
      await s.applyTheme('Forest');
      await wait();
      expect((await fills()).first, accent);
      expect(await fills(), isNot(contains(red)));
      await s.stepBack();
      await wait();
      expect(await fills(), before);
      await s.stepBack(redo: true);
      await wait();
      expect((await fills()).first, accent);
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('a line in another colour, and a table not themed, keep their colours', () {
    const rels = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    String tbl(String name, String colour) => '<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="2" name="$name"/></p:nvGraphicFramePr>'
        '<a:lnL w="1"><a:solidFill><a:srgbClr val="$colour"/></a:solidFill></a:lnL></p:graphicFrame>';
    final zip = Zip();
    for (final part in {
      'ppt/slides/slide1.xml': '${tbl('Table 1', '000000')}${tbl('$themedTable 2', '123456')}${tbl('$themedTable 3', '000000')}',
      'ppt/slides/_rels/slide1.xml.rels': '<Relationship Id="a" Type="$rels/slideLayout" Target="../slideLayouts/l.xml"/>',
      'ppt/slideLayouts/_rels/l.xml.rels': '<Relationship Id="a" Type="$rels/slideMaster" Target="../slideMasters/m.xml"/>',
      'ppt/slideMasters/_rels/m.xml.rels': '<Relationship Id="a" Type="$rels/theme" Target="../theme/theme1.xml"/>',
      'ppt/theme/theme1.xml': '<a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1>',
    }.entries) {
      zip.write(part.key, part.value);
    }
    themeTableLines(zip, 'ppt/slides/slide1.xml');
    final made = zip.text('ppt/slides/slide1.xml')!;
    expect(RegExp(r'(?:srgbClr|schemeClr) val="(\w+)"').allMatches(made).map((m) => m[1]), ['000000', '123456', 'dk1']);
  });
}
