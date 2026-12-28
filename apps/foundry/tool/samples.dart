// Small example files made through the engine, for screenshots and by-hand
// trials:  dart run tool/samples.dart <folder>
import 'dart:io';

import 'package:foundry/doc/files.dart';
import 'package:foundry/engine/engine.dart';

import 'package:foundry/ui/borders.dart';

import 'coverage.dart';

Future<void> main(List<String> args) async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final out = args[0];
  void para(Doc d, String style, String text) {
    d.uno('.uno:StyleApply', {'Style': ('string', style), 'FamilyName': ('string', 'ParagraphStyles')});
    d.type(text);
    d.uno('.uno:InsertPara');
  }

  var d = await Doc.blank('docx');
  para(d, 'Title', 'Harbour survey');
  para(d, 'Subtitle', 'Second quarter · draft for review');
  para(d, 'Heading 1', 'Summary');
  para(d, 'Text body', 'The quay wall is sound along most of its length. Two stretches near the old crane need repointing before winter, and one mooring ring should be replaced.');
  para(d, 'Heading 2', 'What was checked');
  d.uno('.uno:DefaultBullet');
  d.type('Wall face and joints');
  d.uno('.uno:InsertPara');
  d.type('Mooring rings and ladders');
  d.uno('.uno:InsertPara');
  d.type('Drainage behind the wall');
  d.uno('.uno:InsertPara');
  d.uno('.uno:DefaultBullet');
  para(d, 'Heading 2', 'Costs');
  d.uno('.uno:InsertTable', {'Columns': ('long', 3), 'Rows': ('long', 3)});
  for (final c in ['Item', 'When', 'Cost', 'Repointing', 'October', '4 200', 'Mooring ring', 'September', '380']) {
    d.type(c);
    d.key(1282);
  }
  await d.wait(800);
  (await d.save()).copySync('$out/Harbour survey.docx');
  await d.close();

  d = await Doc.blank('xlsx');
  const rows = [
    ['Item', 'January', 'February', 'March', 'Total'],
    ['Rent', '950', '950', '950', '=SUM(B2:D2)'],
    ['Food', '310', '286', '342', '=SUM(B3:D3)'],
    ['Travel', '84', '120', '96', '=SUM(B4:D4)'],
    ['Power', '72', '69', '58', '=SUM(B5:D5)'],
    ['Total', '=SUM(B2:B5)', '=SUM(C2:C5)', '=SUM(D2:D5)', '=SUM(E2:E5)'],
  ];
  for (var r = 0; r < rows.length; r++) {
    for (var c = 0; c < rows[r].length; c++) {
      d.cell('${'ABCDE'[c]}${r + 1}', rows[r][c]);
    }
  }
  d.go('A1:E1');
  d.uno('.uno:Bold');
  d.uno('.uno:BackgroundColor', {'BackgroundColor': ('long', 0xCFE8DA)});
  d.go('B2:E6');
  d.uno('.uno:NumberFormatCurrency');
  d.go('A1:E6');
  d.engine.send(['uno', '.uno:SetBorderStyle', borderArguments('All'), 1]);
  d.go('A1');
  d.uno('.uno:Insert', {'Index': ('unsigned short', 2), 'Name': ('string', 'Notes')});
  await d.wait(500);
  d.engine.send(['part', 0, 0]);
  d.go('B6');
  await d.wait(800);
  (await d.save()).copySync('$out/Budget.xlsx');
  await d.close();

  d = await Doc.blank('pptx');
  Future<void> into(int x, int y, String text) async {
    for (final clicks in [1, 2]) {
      d.engine.mouse(0, x, y, clicks, 1, 0);
      d.engine.mouse(1, x, y, clicks, 1, 0);
      await d.wait(200);
    }
    for (final c in text.codeUnits) {
      d.key(c == 32 ? 1284 : 0, c);
    }
    await d.wait(300);
    d.key(1281);
    d.key(1281);
    await d.wait(200);
  }

  await into(7900, 1500, 'Harbour survey');
  await into(7900, 4800, 'Second quarter');
  d.uno('.uno:InsertPage');
  await d.wait(500);
  await into(7900, 700, 'What needs doing');
  await into(7900, 3500, 'Repoint the wall by the old crane');
  d.uno('.uno:InsertPage');
  await d.wait(500);
  await into(7900, 700, 'Costs and timing');
  d.engine.send(['part', 0, 0]);
  await d.wait(800);
  (await d.save()).copySync('$out/Harbour survey.pptx');
  await d.close();
  d = await Doc.blank('docx');
  d.type('locked words');
  await d.wait(800);
  await d.engine.save('l.docx', 'docx', lockOptions('docx', 'zebra'));
  File('${d.dir.path}/l.docx').copySync('$out/Locked.docx');
  await d.close();
  exit(0);
}
