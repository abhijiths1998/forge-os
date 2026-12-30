// A theme chosen is set on the live master slides: what is put on a slide
// afterwards, and what is there and follows a theme colour, shows its colours
// at once and after saving and opening again; undo takes it back.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/themes.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> pause([int ms = 1000]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-theme');
  tearDownAll(() => dir.deleteSync(recursive: true));
  final spec = EngineSpec(binary: binary.absolute.path);

  Future<List<Object?>> shape(DocSession s, int slide, int n, List<Map<String, Object?>> then) => s.api([
        {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
        {'call': ['pages', 'getByIndex', slide], 'let': 'page'},
        {'call': ['page', 'getByIndex', n], 'let': 'shape'},
        ...then,
      ]);

  Future<int> count(DocSession s, int slide) async => (await s.api([
        {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
        {'call': ['pages', 'getByIndex', slide], 'let': 'page'},
        {'call': ['page', 'getCount'], 'let': 'n'},
        {'out': {r'$ref': 'n'}},
      ])).single as int;

  Future<int> fill(DocSession s, int slide, int n) async => (await shape(s, slide, n, [
        {'get': ['shape', 'FillColor'], 'let': 'c'},
        {'out': {r'$ref': 'c'}},
      ])).single as int;

  /// The series colours of the chart that is shape [n] of [slide].
  Future<List<int>> series(DocSession s, int slide, int n) async {
    // The older interface names the series' colours by number.
    final out = <int>[];
    for (var i = 0; i < 2; i++) {
      final v = await shape(s, slide, n, [
        {'get': ['shape', 'Model'], 'let': 'chart'},
        {'call': ['chart', 'getDiagram'], 'let': 'diagram'},
        {'call': ['diagram', 'getDataRowProperties', i], 'let': 'row'},
        {'get': ['row', 'FillColor'], 'let': 'c'},
        {'out': {r'$ref': 'c'}},
      ]);
      out.add(v.single as int);
    }
    return out;
  }

  Future<void> esc(DocSession s) async {
    for (var i = 0; i < 2; i++) {
      s.engine.key(0, 0, 1281);
      s.engine.key(1, 0, 1281);
      await pause(500);
    }
  }

  Future<void> rectangle(DocSession s) async {
    s.run('.uno:BasicShapes.rectangle');
    await pause();
    await esc(s);
  }

  Future<void> chart(DocSession s) async {
    s.run('.uno:InsertObjectChart');
    await pause(2500);
    await esc(s);
    await s.themeNewChart();
  }

  const slow = Timeout(Duration(minutes: 4));

  for (final (name, theme) in [('a dark', 'Midnight'), ('a light', 'Harbour')]) {
    test('$name theme: new shapes and charts have its accent, before and after reopening, until undone', () async {
      var s = await DocSession.open(spec, kind: DocKind.slides);
      try {
        await pause(2500);
        final accent = slideThemes[theme]!.accents;
        await rectangle(s);
        final first = await count(s, 0) - 1;
        expect(await fill(s, 0, first), 0x18a303, reason: 'LibreOffice\'s own, before');
        await chart(s);
        final drawn = await count(s, 0) - 1;
        final own = await series(s, 0, drawn);
        await s.applyTheme(theme);
        expect(await fill(s, 0, first), accent[0], reason: 'a shape that was there');
        expect(await series(s, 0, drawn), accent.sublist(0, 2), reason: 'a chart that was there');
        await s.stepBack();
        await pause();
        expect(await fill(s, 0, first), 0x18a303);
        expect(await series(s, 0, drawn), own);
        await s.stepBack(redo: true);
        await pause();
        expect(await fill(s, 0, first), accent[0]);
        expect(await series(s, 0, drawn), accent.sublist(0, 2));
        await rectangle(s);
        final second = await count(s, 0) - 1;
        await chart(s);
        final later = await count(s, 0) - 1;
        expect(await fill(s, 0, second), accent[0], reason: 'a new shape');
        expect(await series(s, 0, later), accent.sublist(0, 2), reason: 'a new chart');
        final to = '${dir.path}/$theme.pptx';
        expect(await s.save(to), isNull);
        // The empty title and text still only prompt: no words of theirs.
        final zip = Zip.read(File(to).readAsBytesSync())!;
        for (final part in zip.names.where((n) => n.startsWith('ppt/slides/slide') || n.startsWith('ppt/notesSlides/notes'))) {
          expect(zip.text(part), isNot(contains('Click to add')), reason: part);
        }
        await s.close();
        s = await DocSession.open(spec, source: to);
        await pause(2500);
        expect([await fill(s, 0, first), await fill(s, 0, second)], [accent[0], accent[0]]);
        expect(await series(s, 0, later), accent.sublist(0, 2));
      } finally {
        await s.close();
      }
    }, skip: noEngine, timeout: slow);
  }

  test('a presentation from PowerPoint: its chart and new shapes follow the theme chosen, and go back', () async {
    final from = '${dir.path}/from.pptx';
    pptx(from);
    var s = await DocSession.open(spec, source: from);
    try {
      await pause(3000);
      final chartShape = await count(s, 1) - 2; // picture, chart, table
      final file = await series(s, 1, chartShape).catchError((_) => <int>[]);
      await rectangle(s);
      final first = await count(s, 0) - 1;
      final before = await fill(s, 0, first);
      await s.applyTheme('Paper');
      expect(await fill(s, 0, first), 0x9c4a2f);
      if (file.isNotEmpty) expect((await series(s, 1, chartShape)).first, isNot(file.first));
      await s.stepBack();
      await pause();
      expect(await fill(s, 0, first), before);
      if (file.isNotEmpty) expect(await series(s, 1, chartShape), file);
      await s.stepBack(redo: true);
      await pause();
      final to = '${dir.path}/back.pptx';
      expect(await s.save(to), isNull);
      await s.close();
      s = await DocSession.open(spec, source: to);
      await pause(2500);
      // Read back, the shapes are not all in the order they were.
      expect([for (var n = 0; n < await count(s, 0); n++) await fill(s, 0, n)], contains(0x9c4a2f));
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: slow);

  test('a second master takes the theme too', () async {
    final s = await DocSession.open(spec, kind: DocKind.slides);
    try {
      await pause(2500);
      await s.api([
        {'call': ['doc', 'getMasterPages'], 'let': 'masters'},
        {'call': ['masters', 'insertNewByIndex', 1], 'let': 'second'},
        {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
        {'call': ['pages', 'getByIndex', 0], 'let': 'page'},
        {'call': ['page', 'setMasterPage', {r'$ref': 'second'}]},
      ]);
      await s.applyTheme('Midnight');
      await rectangle(s);
      final made = await count(s, 0) - 1;
      expect(await fill(s, 0, made), 0x6ea8fe);
      for (var m = 0; m < 2; m++) {
        final v = await s.api([
          {'call': ['doc', 'getMasterPages'], 'let': 'masters'},
          {'call': ['masters', 'getByIndex', m], 'let': 'page'},
          {'get': ['page', 'Theme'], 'let': 't'},
          {'call': ['t', 'getColorSet'], 'let': 'c'},
          {'out': {r'$ref': 'c'}},
        ]);
        expect(v.single, slideThemes['Midnight']!.scheme, reason: 'master $m');
      }
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: slow);
}
