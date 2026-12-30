// What a person trying Lattice found broken: .csv files, formulas typed key by
// key, references across sheets, pasted formulas and where a chart lands.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/csv.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/sheet_ops.dart';
import 'package:foundry/doc/sheet_paste.dart';
import 'package:foundry/doc/sheet_uno.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/sheet_tools.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';
final spec = EngineSpec(binary: binary.absolute.path);

Future<void> pause([int ms = 800]) => Future<void>.delayed(Duration(milliseconds: ms));

/// Types [text] key by key, at a person's speed.
Future<void> type(DocSession s, String text) async {
  for (final c in text.codeUnits) {
    final (char, code) = switch (c) {
      0x0A => (13, 1280), // Enter
      0x09 => (9, 1282), // Tab
      >= 97 && <= 122 => (c, 512 + c - 97),
      >= 65 && <= 90 => (c, 512 + c - 65 + 0x1000),
      _ => (c, 0),
    };
    s.engine.key(0, char, code);
    s.engine.key(1, char, code);
    await pause(40);
  }
}

Future<void> go(DocSession s, String at) async {
  s.look('.uno:GoToCell', {'ToPoint': ('string', at)});
  await pause(300);
}

/// What the cells of the sheet looked at hold, as typed and as shown.
Future<List<(String, String)>> cells(DocSession s, List<String> names) async {
  final v = await s.engine.api([
    {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'},
    for (final (i, n) in names.indexed) ...[
      {'call': ['sheet', 'getCellRangeByName', n], 'let': 'c$i'},
      {'get': ['c$i', 'FormulaLocal'], 'let': 'f$i'},
      {'call': ['c$i', 'getString'], 'let': 's$i'},
      {'out': {r'$ref': 'f$i'}},
      {'out': {r'$ref': 's$i'}},
    ],
  ]);
  return [for (var i = 0; i < names.length; i++) ('${v[i * 2]}', '${v[i * 2 + 1]}')];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a .csv says how it is written and is written so again', () {
    final comma = Csv.read('a,"x,y"\n1,2\n'.codeUnits);
    expect((comma.separator, comma.encoding, comma.crlf), (',', CsvEncoding.utf8, false));
    final semi = Csv.read('name;price\r\n"a;b";1,50\r\n'.codeUnits);
    expect((semi.separator, semi.crlf, semi.decimalComma), (';', true, true));
    expect(Csv.read('a\tb, c\n1\t2\n'.codeUnits).separator, '\t');
    final latin = [0x63, 0x61, 0x66, 0xE9, 0x3B, 0x80, 0x0A]; // café;€ as Windows writes it
    final old = Csv.read(latin);
    expect(old.encoding, CsvEncoding.windows1252);
    expect(old.decode(latin), 'café;€\n');
    expect(old.write(old.forEngine(latin)).$1, latin);
    expect(old.write([0xE2, 0x98, 0x83]).changed, isTrue); // a snowman: not in that encoding
    final wide = [0xFF, 0xFE, 0x61, 0, 0x2C, 0, 0x62, 0, 0x0A, 0];
    expect(Csv.read(wide).write(Csv.read(wide).forEngine(wide)).$1, wide);
    final said = 'sep=;\na;b\n'.codeUnits;
    expect(Csv.read(said).write(Csv.read(said).forEngine(said)).$1, said);
  });

  test('a pasted formula that reaches outside stays words', () {
    for (final ok in ['=SUM(A1:A3)', '=B4*2', '=Sheet1!D7', '=IF(A1>1,"y","n")']) {
      expect(safeFormula(ok), isTrue, reason: ok);
    }
    for (final no in ['=DDE("a";"b";"c")', '=webservice("http://x")', '=HYPERLINK("x")', "=cmd|'/c calc'!A1", "='file:///etc/x.ods'#\$S.A1", '=[1]Sheet1!A1', '=INDIRECT(A1)', 'plain', '=']) {
      expect(safeFormula(no), isFalse, reason: no);
    }
  });

  group('through the engine', skip: noEngine, () {
    test('a semicolon .csv opens in columns, its tab named, and saves as it was', () async {
      final dir = Directory.systemTemp.createTempSync('csv-');
      final file = File('${dir.path}/my prices.csv');
      // Windows-1252, semicolons, decimal commas, CRLF.
      file.writeAsBytesSync([...'name;price\r\ncaf'.codeUnits, 0xE9, ...';1,5\r\n"a;b";2,25\r\n'.codeUnits]);
      final before = file.readAsBytesSync();
      final s = await DocSession.open(spec, source: file.path);
      await pause();
      expect(s.parts, ['my prices']);
      final got = await cells(s, ['A2', 'B2', 'A3']);
      // Read as numbers, shown with a point, written back with the comma.
      expect([for (final c in got) c.$2], ['café', '1.5', 'a;b']);
      expect(await s.save(), isNull);
      expect(file.readAsBytesSync(), before);
      await s.close();
      dir.deleteSync(recursive: true);
    });

    test('formulas typed key by key are what was typed, in Excel\'s way', () async {
      final s = await DocSession.open(spec, kind: DocKind.sheet);
      await pause();
      await go(s, 'A1');
      await type(s, 'apple\t7\npear\t4\n');
      await go(s, 'A10');
      await type(s, '=SUM(B1:B2)\n=IF(B1>1,"yes","no")\n=VLOOKUP("pear",A1:B2,2,0)\t=SUM(B1,IF(B2>3,MAX(B1:B2),0))\n');
      await pause();
      // The function help never becomes a window that takes the keys.
      expect(s.windows.values.where((w) => w.type == 'tooltip'), isEmpty);
      final got = await cells(s, ['A10', 'A11', 'A12', 'B12']);
      expect([for (final c in got) c.$2], ['11', 'yes', '4', '14']);
      // As the formula bar has it.
      await go(s, 'A11');
      expect(s.cellFormula, '=IF(B1>1,"yes","no")');
      // Saving as OpenDocument, as the recovery copy does every half minute,
      // used to leave Calc wanting ";" between a function's arguments.
      expect(await s.save('${s.recovery.directory.path}/kept.ods'), isNull);
      await go(s, 'A13');
      await type(s, '=IF(B1>1,B1,0)\n');
      await pause();
      expect((await cells(s, ['A13'])).single.$2, '7');
      await go(s, 'A11');
      await pause();
      expect(s.cellFormula, '=IF(B1>1,"yes","no")');
      s.run('.uno:Insert', {'Name': ('string', 'Other'), 'Index': ('unsigned short', 2)});
      await pause();
      s.engine.send(['state']);
      await pause();
      s.setPart(1);
      await go(s, 'A1');
      await type(s, '=Sheet1!B1+1\n');
      await pause();
      expect((await cells(s, ['A1'])).single.$2, '8');
      await go(s, 'A1');
      expect(s.cellFormula, '=Sheet1!B1+1');
      await s.close();
    });

    test('pasted formulas become formulas, the unsafe stay words, a chart lands beside', () async {
      final s = await DocSession.open(spec, kind: DocKind.sheet);
      await pause();
      await go(s, 'A1');
      await pasteTable(s, [
        ['2', '=A1*3'],
        ['=DDE("a";"b";"c")', '=SUM(A1,B1)'],
      ]);
      await pause();
      final got = await cells(s, ['B1', 'A2', 'B2']);
      expect([for (final c in got) c.$2], ['6', '=DDE("a";"b";"c")', '8']);
      // Lists taken from cells, directly and by name, under Excel's notation.
      await setValidation(s.engine, const CellRange(5, 1, 5, 1), Validation(type: Validation.list, first: 'A1:B1'));
      expect(await listChoices(s.engine, const CellRange(5, 1, 5, 1)), ['2', '6']);
      await go(s, 'A1:B2');
      s.run('.uno:InsertObjectChart');
      await pause(2000);
      s.engine.key(0, 0, 1281);
      s.engine.key(1, 0, 1281);
      await pause();
      await placeChart(s.engine);
      final at = await s.engine.api([
        {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'},
        {'call': ['sheet', 'getDrawPage'], 'let': 'page'},
        {'call': ['page', 'getByIndex', 0], 'let': 'chart'},
        {'call': ['chart', 'getPosition'], 'let': 'p'},
        {'call': ['sheet', 'getCellRangeByName', 'C1'], 'let': 'c'},
        {'get': ['c', 'Position'], 'let': 'free'},
        {'out': {r'$ref': 'p'}},
        {'out': {r'$ref': 'free'}},
      ]);
      expect((at[0] as Map)['X'] as int, greaterThan((at[1] as Map)['X'] as int));
      await s.close();
    });
  });
}
