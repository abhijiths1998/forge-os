import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/files.dart';
import 'package:foundry/doc/functions.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/actions.dart';
import 'package:foundry/ui/borders.dart';
import 'package:foundry/ui/print.dart';
import 'package:foundry/ui/sheet_headers.dart';

import '../tool/corpus.dart';

void main() {
  test('frames survive being split anywhere', () {
    final bytes = <int>[];
    for (final text in ['{"a":1}', '', 'x' * 5000]) {
      final head = ByteData(4)..setUint32(0, text.length + 1, Endian.host);
      bytes
        ..addAll(head.buffer.asUint8List())
        ..add(0x4a)
        ..addAll(text.codeUnits);
    }
    for (final step in [1, 3, 7, 4096, bytes.length]) {
      final got = <String>[];
      final r = FrameReader();
      for (var i = 0; i < bytes.length; i += step) {
        r.add(bytes.sublist(i, (i + step).clamp(0, bytes.length)), (type, body) => got.add(String.fromCharCodes(body)));
      }
      expect(got, ['{"a":1}', '', 'x' * 5000], reason: 'step $step');
    }
  });

  test('a NUL in a field cannot add a field', () {
    final c = encodeCommand(['text', 'a\u0000quit']);
    expect(c.sublist(4).where((b) => b == 0).length, 1);
  });

  test('the box has no network and only the work folder of the user\'s files', () {
    final line = const EngineSpec(binary: '/opt/e').command('/w', ['x.docx']);
    expect(line.first, '/usr/bin/bwrap');
    expect(line, containsAll(['--unshare-all', '--clearenv']));
      expect(line, isNot(contains('--die-with-parent')), reason: 'it kills engines when a VM thread retires');
    expect(line, isNot(contains('--share-net')));
    final home = Platform.environment['HOME']!;
    for (var i = 0; i < line.length; i++) {
      if (line[i] == '--bind') expect(line[i + 1], '/w');
      if (line[i].startsWith('--ro-bind') && line[i + 1].startsWith(home)) expect(line[i + 1], contains('fonts'));
    }
  });

  group('saving', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('foundry-test-'));
    tearDown(() => dir.deleteSync(recursive: true));

    File file(String name, String text) => File('${dir.path}/$name')..writeAsStringSync(text);

    test('replaces the file and keeps its mode, leaving nothing behind', () async {
      final old = file('a.docx', 'old');
      Process.runSync('chmod', ['640', old.path]);
      await replaceFile(file('made', 'new'), old.path);
      expect(old.readAsStringSync(), 'new');
      expect(old.statSync().mode & 0x1ff, 0x1a0);
      expect(dir.listSync().length, 2);
    });

    test('keeps the old file when the new one is empty or missing', () async {
      final old = file('a.docx', 'old');
      await expectLater(replaceFile(file('made', ''), old.path), throwsA(isA<FileSystemException>()));
      await expectLater(replaceFile(File('${dir.path}/none'), old.path), throwsA(isA<FileSystemException>()));
      expect(old.readAsStringSync(), 'old');
      expect(dir.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
    });

    test('writes through a link, not over it', () async {
      file('real.docx', 'old');
      Link('${dir.path}/link.docx').createSync('${dir.path}/real.docx');
      await replaceFile(file('made', 'new'), '${dir.path}/link.docx');
      expect(FileSystemEntity.typeSync('${dir.path}/link.docx', followLinks: false), FileSystemEntityType.link);
      expect(File('${dir.path}/real.docx').readAsStringSync(), 'new');
    });
  });

  test('warns where a format loses something, and only there', () {
    expect(lossWarning(DocKind.text, 'docx', 'docx'), isNull);
    expect(lossWarning(DocKind.text, 'docx', 'txt'), contains('words'));
    expect(lossWarning(DocKind.sheet, 'xlsx', 'csv'), contains('sheet'));
    expect(lossWarning(DocKind.text, 'docm', 'docx'), contains('macros'));
    expect(lossWarning(DocKind.text, 'odt', 'docx'), isNotNull);
  });

  test('formula completion', () {
    expect(suggest('=SU', 3).map((f) => f.$1), containsAll(['SUM', 'SUMIF']));
    expect(suggest('SU', 2), isEmpty);
    expect(suggest('="SU', 4), isEmpty);
    expect(suggest('=A1', 3), isEmpty);
    expect(complete('=1+su', 5, 'SUM'), ('=1+SUM(', 7));
  });

  test('lp is given only what was checked', () {
    expect(lpArguments('p', '2', '1-3, 5', true, 'f'), ['-d', 'p', '-n', '2', '-P', '1-3,5', '-o', 'sides=two-sided-long-edge', '--', 'f']);
    expect(lpArguments('p', '0', '', false, 'f'), isNull);
    expect(lpArguments('p', '1', '-o raw', false, 'f'), isNull);
  });

  test('sheet headers: each size is where a band ends', () {
    final b = bands([
      {'text': 0, 'size': 0},
      {'text': 'A', 'size': 85},
      {'text': 'B', 'size': 170},
    ], 15);
    expect([for (final x in b) (x.label, x.start, x.end)], [('A', 0.0, 1275.0), ('B', 1275.0, 2550.0)]);
    expect(bands(null, 15), isEmpty);
  });

  test('border arguments are LibreOffice\'s shape', () {
    final all = jsonDecode(borderArguments('All')) as Map<String, dynamic>;
    expect((all['OuterBorder'] as Map)['value'], hasLength(9));
    expect((all['InnerBorder'] as Map)['value'], hasLength(5));
  });

  test('a password locks only the formats that can be', () {
    expect(lockOptions('docx', 'a,b'), ',Password=a,bPASSWORDEND');
    expect(lockOptions('csv', 'a'), '');
    expect(lockOptions('docx', ''), '');
  });

  test('centimetres', () {
    expect(centimetres('2,5'), 2500);
    expect(centimetres('x'), isNull);
    expect(centimetres('-1'), isNull);
  });

  test('kinds by extension', () {
    expect(kindOf('/a/B.DOCX'), DocKind.text);
    expect(kindOf('x.xlsx'), DocKind.sheet);
    expect(kindOf('x.pptx'), DocKind.slides);
    expect(kindOf('x.exe'), isNull);
  });

  test('what a saved file no longer holds is named', () {
    final dir = Directory.systemTemp.createTempSync('fid');
    pptx('${dir.path}/a.pptx');
    xlsx('${dir.path}/a.xlsx');
    final deck = File('${dir.path}/a.pptx').readAsBytesSync();
    final book = File('${dir.path}/a.xlsx').readAsBytesSync();
    expect(losses(inventory(deck)!, inventory(deck)!), isEmpty);
    expect(losses(inventory(book)!, inventory(book)!), isEmpty);
    writeZip('${dir.path}/b.pptx', {
      for (final e in unzip(deck)!.entries)
        e.key: e.key == 'ppt/slides/slide1.xml' ? utf8.decode(e.value).replaceAll('<p:fade/>', '').replaceAll('With a comment and notes', '') : e.value,
    });
    final lost = losses(inventory(deck)!, inventory(File('${dir.path}/b.pptx').readAsBytesSync())!);
    expect(lost, contains('fade transitions'));
    expect(lost.where((l) => l.startsWith('some text')), isNotEmpty);
    expect(inventory(Uint8List.fromList([1, 2, 3])), isNull);
    final slides = slideShow(deck);
    final zip = Zip.read(deck)!;
    expect([for (final s in zip.slides()) transitionOf(zip.text(s)!)?.effect], ['fade', 'cut', 'wipe', null]);
    expect(slides.first.notes, 'Say this aloud');
    expect([for (final s in slides) s.hidden], [false, false, false, true]);
    dir.deleteSync(recursive: true);
  });

  test('a changed cell is named by its address, a volatile one is not', () {
    Uint8List book(String rows) {
      final dir = Directory.systemTemp.createTempSync('cells');
      writeZip('${dir.path}/a.xlsx', {
        'xl/workbook.xml': '<workbook><sheets><sheet name="S" sheetId="1" r:id="a"/></sheets></workbook>',
        'xl/_rels/workbook.xml.rels': '<Relationships><Relationship Id="a" Type="x/worksheet" Target="s.xml"/></Relationships>',
        'xl/s.xml': '<worksheet><sheetData><row r="1">$rows</row></sheetData></worksheet>',
      });
      final bytes = File('${dir.path}/a.xlsx').readAsBytesSync();
      dir.deleteSync(recursive: true);
      return bytes;
    }

    final before = book('<c r="A1"><v>1.5</v></c><c r="B1"><f t="shared" si="0" ref="B1:C1">A1*2</f><v>3</v></c><c r="C1"><f t="shared" si="0"/><v>6</v></c>'
        '<c r="D1"><f>NOW()</f><v>1</v></c><c r="E1"><f>D1+1</f><v>2</v></c><c r="F1" t="b"><v>1</v></c>');
    // The same written another way, with other values where time has passed.
    final same = book('<c r="A1"><v>1.5000000000001</v></c><c r="B1"><f>a1 * 2</f><v>3</v></c><c r="C1"><f>B1*2</f><v>6</v></c>'
        '<c r="D1"><f>NOW()</f><v>7</v></c><c r="E1"><f>D1+1</f><v>8</v></c><c r="F1" t="b"><f>TRUE()</f><v>1</v></c>');
    expect(losses(inventory(before)!, inventory(same)!), isEmpty);
    final changed = book('<c r="A1"><v>1.6</v></c><c r="B1"><f>A1*3</f><v>3</v></c><c r="C1"><f>B1*2</f><v>6</v></c>'
        '<c r="D1"><f>NOW()</f><v>7</v></c><c r="E1"><f>D1+1</f><v>8</v></c><c r="F1" t="b"><v>1</v></c>');
    expect(losses(inventory(before)!, inventory(changed)!).first, '2 cells would change: A1, B1');
  });
}
