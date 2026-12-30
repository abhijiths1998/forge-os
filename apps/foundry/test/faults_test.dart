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

import 'apart.dart';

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
  apart();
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

  test('what a number would lose is taken as text; only changed fields are written anew', () {
    const csv = Csv();
    for (final v in ['007', '+44 20', '-012', '1234567890123456', '1-2', '3/4', '1/2/26', '1 1/2', 'Mar 5', '1-Jan', '1E5']) {
      expect(csv.mustStayText(v), isTrue, reason: v);
    }
    for (final v in ['7', '0.50', '-0.5', '0', '123456789012345', '2026-12-31', '31/12/2026', '10:30', '00:30', 'May', 'abc', '']) {
      expect(csv.mustStayText(v), isFalse, reason: v);
    }
    const file = 'a,"b",0.50\r\n\r\n"two\nlines",,x\r\nz';
    const base = 'a,b,0.50\n,,\n"two\nlines",,x\nz,,\n';
    String write(String made) => String.fromCharCodes(const Csv(crlf: true).write(made.codeUnits, original: file.codeUnits, base: base.codeUnits).$1);
    expect(write(base), file);
    expect(write(base.replaceFirst('a,b,', 'a,c,')), file.replaceFirst('"b"', '"c"'));
    expect(write(base.replaceFirst('z,,', 'z,9,')), '$file,9');
    expect(write(base.replaceFirst(',,\n', ',,\nnew,,\n')), file.replaceFirst('\r\n\r\n', '\r\n\r\nnew\r\n'));
    expect(write('${base}end,,\n'), '$file\r\nend');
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
    test('a column kept as words for its 007 is said, and can be made numbers', () async {
      final dir = Directory.systemTemp.createTempSync('foundry-kept');
      final file = File('${dir.path}/kept.csv')..writeAsStringSync('name,code,n\nbolt,007,1\nnut,+5,2\nwasher,x12,3\n');
      final s = await DocSession.open(spec, kind: DocKind.sheet, source: file.path);
      await pause();
      expect(s.csvNote!.text, 'Column B is kept as text so that 007 stays as it is. Sums skip it.');
      Future<List<String>> read() async => [for (final c in await cells(s, ['B1', 'B2', 'B3', 'B4', 'D2'])) c.$2];
      s.look('.uno:GoToCell', {'ToPoint': ('string', 'D2')});
      await pause(300);
      await type(s, '=SUM(B2:B4)\n');
      await pause();
      expect(await read(), ['code', '007', '+5', 'x12', '0']);
      await s.useAsNumbers(s.csvNote!.columns);
      await pause();
      expect(s.csvNote, isNull);
      expect(await read(), ['code', '7', '5', 'x12', '12']);
      expect(s.modified, isTrue);
      expect(await s.save(), isNull);
      expect(file.readAsStringSync(), startsWith('name,code,n\nbolt,7,1,12\nnut,5,2\nwasher,x12,3\n'));
      await s.close();
      dir.deleteSync(recursive: true);
    });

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

    test('a nasty .csv of 50,000 rows is saved byte for byte, but for what was changed', () async {
      final dir = Directory.systemTemp.createTempSync('csv-');
      final file = File('${dir.path}/nasty.csv');
      final rows = [
        'code,phone,long,range,part,price,note,extra',
        '007,+441632960000,1234567890123456789,1-2,3/4,0.50,"say ""hi"", twice",',
        '0012,+1,9999999999999999,10-12,1/2,12.00,"first\r\nsecond",',
        ',,,,,,,',
        '"quoted", spaced ,=SUM(A1),1E5,Mar 5,7.10,,end',
        'short,row',
        '',
        for (var i = 8; i <= 50000; i++) '0$i,+$i,${i}0000000000000000,$i-2,$i/4,$i.50,"n, $i",',
        'last,"no new line",,,,1.20,,',
      ];
      final bytes = [0xEF, 0xBB, 0xBF, ...rows.join('\r\n').codeUnits];
      file.writeAsBytesSync(bytes);
      final took = Stopwatch()..start();
      var s = await DocSession.open(spec, source: file.path);
      await pause();
      expect(s.modified, isFalse);
      final got = await cells(s, ['A2', 'B2', 'C2', 'D2', 'E2', 'F2', 'F3', 'F9']);
      expect([for (final c in got) c.$2], ['007', '+441632960000', '1234567890123456789', '1-2', '3/4', '0.50', '12.00', '9.50']);
      expect(await s.save(), isNull);
      expect(file.readAsBytesSync(), bytes);
      // ignore: avoid_print
      print('50,000 rows opened and saved in ${took.elapsed}');

      await go(s, 'F2');
      await type(s, '0.75\n');
      await go(s, 'A40000');
      await type(s, 'changed\n');
      await pause();
      expect(await s.save(), isNull);
      final want = [...rows];
      want[1] = want[1].replaceFirst(',0.50,', ',0.75,');
      want[39999] = want[39999].replaceFirst(RegExp('^[^,]*'), 'changed');
      final now = String.fromCharCodes(file.readAsBytesSync().skip(3)).split('\r\n');
      final all = want.join('\r\n').split('\r\n');
      expect(now.length, all.length);
      expect([for (var i = 0; i < all.length; i++) if (now[i] != all[i]) '$i: ${now[i]} / ${all[i]}'], isEmpty);

      // A row put in moves the rest without rewriting it.
      await s.engine.api([
        {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'},
        {'call': ['sheet', 'getRows'], 'let': 'rows'},
        {'call': ['rows', 'insertByIndex', 2, 1]},
      ], undo: 'row');
      expect(await s.save(), isNull);
      all.insert(2, '');
      expect(String.fromCharCodes(file.readAsBytesSync().skip(3)), all.join('\r\n'));
      await s.close();
      dir.deleteSync(recursive: true);
    }, timeout: const Timeout(Duration(minutes: 5)));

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

    test('one Esc gives up an entry, also after picking a cell, here or on another sheet', () async {
      final s = await DocSession.open(spec, kind: DocKind.sheet);
      await pause();
      s.engine.view(3840, 0, 0, 1200, 800);
      await go(s, 'A1');
      final a1 = s.cell!.center;
      s.run('.uno:Insert', {'Name': ('string', 'Other'), 'Index': ('unsigned short', 2)});
      await pause();
      s.setPart(0);
      await go(s, 'B1');
      await type(s, 'keep\n');
      for (final other in [false, true]) {
        await go(s, 'B1');
        await type(s, '=SUM(');
        if (other) s.setPart(1);
        await pause();
        s.engine.mouse(0, a1.dx.round(), a1.dy.round(), 1, 1, 0);
        s.engine.mouse(1, a1.dx.round(), a1.dy.round(), 1, 1, 0);
        await pause();
        s.cancelEntry();
        await pause();
        expect((s.typing, s.part), (false, 0), reason: 'other sheet: $other');
        expect((await cells(s, ['B1'])).single, ('keep', 'keep'));
      }
      await s.close();
    });

    test('the copy kept against a crash does not cut an entry in two', () async {
      final s = await DocSession.open(spec, kind: DocKind.sheet);
      await pause();
      await go(s, 'A1');
      await type(s, 'hello ');
      await pause();
      s.touched();
      await s.autosave();
      await type(s, 'world\n');
      await pause();
      expect((await cells(s, ['A1'])).single.$2, 'hello world');
      await s.close();
    });

    test('a save in the middle of an entry saves it and leaves it going', () async {
      final dir = Directory.systemTemp.createTempSync('mid-');
      final s = await DocSession.open(spec, kind: DocKind.sheet);
      await pause();
      s.engine.view(3840, 0, 0, 1200, 800);
      await go(s, 'A2');
      final a2 = s.cell!.center;
      await go(s, 'A1');
      await type(s, '5\n7\n');
      Future<void> key(int code) async {
        s.engine.key(0, 0, code);
        s.engine.key(1, 0, code);
        await pause(150);
      }

      Future<String> saved() async {
        expect(await s.save('${dir.path}/m.csv', true), isNull);
        await pause();
        return File('${dir.path}/m.csv').readAsStringSync();
      }

      Future<String> held(String at) async => (await cells(s, [at])).single.$1;
      for (final (at, first, second, end) in [
        ('B1', 'Payment due ', 'in 30 days', 'Payment due in 30 days'),
        ('B2', '00', '12', '12'),
        ('B3', '=SUM(', 'A1:A2)', '=SUM(A1:A2)'),
      ]) {
        await go(s, at);
        await type(s, 'old\n');
        await go(s, at);
        await type(s, first);
        await saved();
        expect((s.typing, s.cellFormula, s.modified), (true, first, true));
        // Escape still has what the cell held before the entry.
        s.cancelEntry();
        await pause();
        expect((s.typing, await held(at)), (false, 'old'));
        await go(s, at);
        await type(s, first);
        expect(await saved(), contains(at == 'B1' ? first : ''));
        await type(s, '$second\n');
        await pause();
        expect(await held(at), end);
      }
      // The cursor inside the words stays there.
      await go(s, 'C1');
      await type(s, 'abcdef');
      await key(769);
      for (var i = 0; i < 3; i++) {
        await key(1026);
      }
      expect(await saved(), contains('abcdef'));
      await type(s, 'XY\n');
      await pause();
      expect(await held('C1'), 'abcXYdef');
      // A reference being picked.
      await go(s, 'C2');
      await type(s, '=SUM(');
      s.engine.mouse(0, a2.dx.round(), a2.dy.round(), 1, 1, 0);
      s.engine.mouse(1, a2.dx.round(), a2.dy.round(), 1, 1, 0);
      await pause();
      await saved();
      expect((s.typing, s.cellFormula), (true, '=SUM(A2'));
      await type(s, ')\n');
      await pause();
      expect((await cells(s, ['C2'])).single, ('=SUM(A2)', '7'));
      // The formula bar's words, not yet in the sheet.
      await go(s, 'D1');
      await type(s, 'before\n');
      await go(s, 'D1');
      s.barEntry = () => 'from the bar';
      expect(await saved(), contains('from the bar'));
      expect(await held('D1'), 'before');
      s.barEntry = null;
      // Written as PDF too.
      await go(s, 'E1');
      await type(s, 'half ');
      expect(await s.exportPdf('${dir.path}/m.pdf'), isNull);
      await type(s, 'and half\n');
      await pause();
      expect(await held('E1'), 'half and half');
      await s.close();
      dir.deleteSync(recursive: true);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('200 entries of 200 characters typed fast, saved between, are all there in the file', () async {
      final dir = Directory.systemTemp.createTempSync('fast-');
      final s = await DocSession.open(spec, kind: DocKind.sheet);
      await pause();
      await go(s, 'A1');
      final want = <String>[];
      final saves = <Future<Object?>>[];
      var k = 0;
      for (var row = 0; row < 200; row++) {
        final text = 'r$row ${List.generate(200, (i) => 'abcdefghij klmnopqrstuvwxyz0123456789'[(row * 7 + i * 3) % 37]).join()}'.substring(0, 199);
        want.add('${text}z');
        for (final c in [...want.last.codeUnits, 13]) {
          final code = c == 13 ? 1280 : c >= 97 ? 512 + c - 97 : c >= 48 && c <= 57 ? 256 + c - 48 : 0;
          s.engine.key(0, c, code);
          s.engine.key(1, c, code);
          await Future<void>.delayed(Duration(milliseconds: 2 + k++ % 4));
          // A person's saves in the middle of entries, the copy kept against
          // a crash, and commands as the app sends them.
          if (k % 397 == 0) saves.add(s.save('${dir.path}/mid.${k.isEven ? 'csv' : 'ods'}', true));
          if (k % 997 == 0) {
            s.touched();
            saves.add(s.autosave());
          }
          if (k % 1501 == 0) s.engine.send(['state']);
          if (k % 2003 == 0) s.look('.uno:Save_nothing');
        }
        if (row % 40 == 17) saves.add(s.save('${dir.path}/t.ods', true));
        if (row % 40 == 37) saves.add(s.save('${dir.path}/t.csv', true));
      }
      await Future.wait(saves);
      expect(await s.save('${dir.path}/all.csv'), isNull);
      final got = File('${dir.path}/all.csv').readAsLinesSync();
      expect(got.length, want.length);
      expect([for (var i = 0; i < want.length; i++) if (got[i] != want[i]) '$i: ${got[i]}'], isEmpty);

      // Saving asked for, and typing on at once: all of it is one entry.
      await go(s, 'C1');
      final done = s.save('${dir.path}/after.csv', true);
      await type(s, '${'long words ' * 20}end\n');
      expect(await done, isNull);
      await pause();
      expect((await cells(s, ['C1'])).single.$2, '${'long words ' * 20}end');
      await s.close();
      dir.deleteSync(recursive: true);
    }, timeout: const Timeout(Duration(minutes: 8)));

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
