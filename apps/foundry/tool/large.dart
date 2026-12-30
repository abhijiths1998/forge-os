// How long a large sheet and a large presentation take to open and to check,
// and whether the engine being worked in still answers meanwhile (the check is
// another engine's work, as in the app).
//
//   FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/large.dart
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/engine/engine.dart';

import 'corpus.dart';
import 'coverage.dart';

/// A sheet of 200,000 rows and five columns.
void bigSheet(String path) {
  final rows = StringBuffer();
  for (var r = 1; r <= 200000; r++) {
    rows.write('<row r="$r"><c r="A$r" t="inlineStr"><is><t>Row $r</t></is></c><c r="B$r"><v>$r</v></c><c r="C$r"><v>${r * 1.25}</v></c>'
        '<c r="D$r"><f>B$r*C$r</f><v>${r * r * 1.25}</v></c><c r="E$r"><v>45000</v></c></row>');
  }
  const m = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"';
  const rt = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  const ct = 'application/vnd.openxmlformats-officedocument.spreadsheetml';
  writeZip(path, {
    '[Content_Types].xml': '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="$ct.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="$ct.worksheet+xml"/></Types>',
    '_rels/.rels': '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="a" Type="$rt/officeDocument" Target="xl/workbook.xml"/></Relationships>',
    'xl/workbook.xml': '<?xml version="1.0"?><workbook $m><sheets><sheet name="Sheet1" sheetId="1" r:id="s"/></sheets></workbook>',
    'xl/_rels/workbook.xml.rels': '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="s" Type="$rt/worksheet" Target="worksheets/sheet1.xml"/></Relationships>',
    'xl/worksheets/sheet1.xml': '<?xml version="1.0"?><worksheet $m><sheetData>$rows</sheetData></worksheet>',
  });
}

/// The corpus's presentation, made 50 MB by films that will not pack.
void bigDeck(String path) {
  pptx('$path.small');
  final parts = unzip(File('$path.small').readAsBytesSync())!;
  final random = Random(1);
  writeZip(path, {
    for (final e in parts.entries) e.key: e.value,
    for (var i = 0; i < 10; i++) 'ppt/media/film$i.bin': Uint8List.fromList(List.generate(5 << 20, (_) => random.nextInt(256))),
  });
}

Future<void> main() async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final made = Directory.systemTemp.createTempSync('large-');
  bigSheet('${made.path}/big.xlsx');
  bigDeck('${made.path}/big.pptx');
  for (final name in ['big.xlsx', 'big.pptx']) {
    final ext = name.split('.').last, file = '${made.path}/$name';
    String size(String f) => '${(File(f).lengthSync() / (1 << 20)).round()} MB';
    Future<(Doc, Directory)> open() async {
      final work = Directory.systemTemp.createTempSync('large-work-');
      File(file).copySync('${work.path}/in.$ext');
      return (await Doc.open('in.$ext', ext, dir: work), work);
    }

    final watch = Stopwatch()..start();
    final (mine, _) = await open();
    final opened = watch.elapsedMilliseconds;
    watch.reset();
    var longest = 0, done = false;
    final checking = () async {
      final (other, dir) = await open();
      await other.engine.save('check.$ext', ext);
      final saved = watch.elapsedMilliseconds;
      final lost = compareFiles('${dir.path}/in.$ext', '${dir.path}/check.$ext');
      await other.close();
      done = true;
      return (saved, watch.elapsedMilliseconds, lost);
    }();
    // Asked again and again while the check runs (the comparison itself is in
    // another isolate in the app, so it is left out of the waiting here).
    while (!done) {
      final one = Stopwatch()..start();
      await mine.engine.values('.uno:ViewAnnotations');
      if (one.elapsedMilliseconds > longest && one.elapsedMilliseconds < 3000) longest = one.elapsedMilliseconds;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final (saved, all, lost) = await checking;
    print('$name (${size(file)}): opens in ${opened / 1000} s; check ${all / 1000} s (${saved / 1000} s the engine, ${(all - saved) / 1000} s comparing); '
        'the open engine answered within $longest ms. Loses: ${lost?.join('; ') ?? 'could not be told'}');
    await mine.close();
  }
  made.deleteSync(recursive: true);
  exit(0);
}
