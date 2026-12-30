// Word's fonts, through the real boxed engine: the open fonts with the same
// widths draw them, lines and pages break the same, the file keeps the names,
// and what is told about a missing font is what LibreOffice does.
//
// With ttf-carlito, ttf-caladea and ttf-liberation installed:
//   FOUNDRY_ENGINE=…/foundry-engine dart run tool/fonts.dart
// Without installing them: unpack the three into <dir>/.local/share/fonts,
// `dart compile exe tool/fonts.dart -o fonts` and run it with HOME=<dir>
// (the box shows the engine a person's own fonts).
import 'dart:io';

import 'package:foundry/doc/fonts.dart';
import 'package:foundry/engine/engine.dart';

import 'coverage.dart';

var failed = 0;
void check(String what, bool ok, [Object? detail]) {
  print('${ok ? 'ok  ' : 'FAIL'} $what${ok || detail == null ? '' : ': $detail'}');
  if (!ok) failed++;
}

final words = 'The quarterly report sets out what was planned, what was done and what is left, '
        'with figures for every office and a note on each of the delays met on the way. ' *
    3;

/// A .docx of [paragraphs] long paragraphs in [font].
Future<Doc> written(String font, int paragraphs) async {
  final d = await Doc.blank('docx');
  d.uno('.uno:CharFontName', {'CharFontName.FamilyName': ('string', font)});
  for (var i = 0; i < paragraphs; i++) {
    d.type(words);
    d.uno('.uno:InsertPara');
  }
  await d.wait(1500);
  return d;
}

/// Where every word of the PDF lands, its fonts, and its pages.
Future<(String, String, int)> printed(Doc d) async {
  final pdf = (await d.save('pdf')).path;
  String run(String program, List<String> args) => Process.runSync(program, args).stdout as String;
  return (
    run('pdftotext', ['-bbox', pdf, '-']).split('\n').where((l) => l.contains('<word')).join('\n'),
    run('pdffonts', [pdf]),
    RegExp(r'Pages:\s+(\d+)').firstMatch(run('pdfinfo', [pdf])) == null ? 0 : int.parse(RegExp(r'Pages:\s+(\d+)').firstMatch(run('pdfinfo', [pdf]))![1]!),
  );
}

/// The same places, to a tenth of a point: line ends and page ends with them.
String places(String bbox) => bbox.replaceAllMapped(RegExp(r'\d+\.\d+'), (m) => double.parse(m[0]!).toStringAsFixed(1));

/// The left and right edge of each word, which a font's widths alone decide.
String widths(String bbox) {
  final found = RegExp(r'xMin="([^"]*)".*?xMax="([^"]*)"[^>]*>([^<]*)<').allMatches(bbox).map((m) => '${double.parse(m[1]!).toStringAsFixed(1)}-${double.parse(m[2]!).toStringAsFixed(1)} ${m[3]}').toList();
  if (found.isEmpty) throw StateError('no words found in the PDF');
  return found.join('\n');
}

Future<void> main() async {
  // Asked as the boxed engine sees it: the system's fonts and the person's own.
  final home = Platform.environment['HOME'] ?? '/nonexistent';
  final have = Process.runSync('fc-list', [':', 'family'], environment: {'XDG_DATA_HOME': '$home/.local/share', 'XDG_CONFIG_HOME': '/nonexistent'}).stdout as String;
  final installed = {for (final line in have.split('\n')) ...line.split(',')};
  final absent = [
    for (final (family, package) in const [('Carlito', 'ttf-carlito'), ('Caladea', 'ttf-caladea'), ('Liberation Sans', 'ttf-liberation')])
      if (!installed.contains(family)) package
  ];
  if (absent.isNotEmpty) {
    print('skipped: package not installed (${absent.join(', ')})');
    exit(0);
  }
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  for (final (name, open) in const [
    ('Calibri', 'Carlito'),
    ('Cambria', 'Caladea'),
    ('Arial', 'Liberation Sans'),
    ('Times New Roman', 'Liberation Serif'),
    ('Courier New', 'Liberation Mono'),
  ]) {
    final a = await written(name, 2), b = await written(open, 2), other = await written('Noto Sans', 2);
    final (got, fonts, _) = await printed(a);
    final (want, _, _) = await printed(b);
    check('$name takes the widths of $open', got.isNotEmpty && widths(got) == widths(want));
    check('$name: the PDF carries ${open.replaceAll(' ', '')}', fonts.contains('+${open.replaceAll(' ', '')}'), fonts);
    check('$name does not measure like Noto Sans', widths((await printed(other)).$1) != widths(got));
    await a.close();
    await b.close();
    await other.close();
  }

  final calibri = await written('Calibri', 14), carlito = await written('Carlito', 14);
  final (got, _, pages) = await printed(calibri);
  final (want, _, _) = await printed(carlito);
  check('a two-page Calibri file has two pages', pages == 2, pages);
  check('and breaks its lines and pages as with Carlito', places(got) == places(want));

  // The name stays: saved, opened again, saved again.
  final first = await calibri.save('docx');
  final dir = Directory.systemTemp.createTempSync('fonts-');
  first.copySync('${dir.path}/in.docx');
  final again = await Doc.open('in.docx', 'docx', dir: dir);
  final xml = parts(await again.save(), r'word/(document|styles)\.xml');
  check('the file still says Calibri after opening and saving', xml.contains('w:ascii="Calibri"') && !xml.contains('Carlito'));
  final (reopened, _, _) = await printed(again);
  check('and reopened it breaks the same', places(reopened) == places(got));
  final use = await FontUse.read(first);
  check('Calibri is matched, not told of', use.matched['Calibri'] == 'Carlito' && !use.missing.containsKey('Calibri'), '${use.matched} ${use.missing}');
  await again.close();
  await carlito.close();
  await calibri.close();

  for (final (ext, type) in const [('xlsx', 'a cell'), ('pptx', 'a slide')]) {
    final d = await Doc.blank(ext);
    if (ext == 'xlsx') {
      d.uno('.uno:CharFontName', {'CharFontName.FamilyName': ('string', 'Calibri')});
      d.cell('A1', 'kept');
    } else {
      d.uno('.uno:AssignLayout', {'WhatLayout': ('long', 20)});
      d.uno('.uno:Text?CreateDirectly:bool=true'); // a text box, being typed in
      await d.wait(800);
      d.uno('.uno:CharFontName', {'CharFontName.FamilyName': ('string', 'Calibri')});
      d.letters('KEPT');
      d.key(1281);
    }
    await d.wait(600);
    check('$type set in Calibri keeps the name in the .$ext', parts(await d.save(), r'(xl/styles|ppt/slides/slide1)\.xml').contains('Calibri'));
    await d.close();
  }

  // Names fontconfig has no alias of its own for, or LibreOffice passes over.
  for (final (name, open) in const [
    ('Calibri Light', 'Carlito'),
    ('Helvetica', 'LiberationSans'),
    ('Times', 'LiberationSerif'),
    ('Courier', 'LiberationMono'),
    ('Cambria Math', 'DejaVuMathTeXGyre'),
  ]) {
    final d = await written(name, 1);
    final file = await d.save('docx');
    final (_, drawn, _) = await printed(d);
    final use = await FontUse.read(file);
    check('$name is drawn with $open and keeps its name', drawn.contains('+$open') && parts(file, r'word/document\.xml').contains('w:ascii="$name"'), drawn);
    check('$name is not told of', use.note == null && use.matched.containsKey(name), '${use.matched} ${use.missing}');
    await d.close();
  }

  // What is not here: the note names it and the stand-in LibreOffice takes.
  final aptos = await written('Aptos', 1);
  final file = await aptos.save('docx');
  final told = await FontUse.read(file);
  check('Aptos is told of', told.missing.containsKey('Aptos') && told.note!.contains('Aptos'), '${told.matched} ${told.missing}');
  final (_, drawn, _) = await printed(aptos);
  check('and the stand-in named is the one in the PDF (${told.missing['Aptos']})', drawn.contains('+${told.missing['Aptos']?.replaceAll(' ', '')}'), drawn);
  await aptos.close();

  print(failed == 0 ? 'all passed' : '$failed failed');
  exit(failed == 0 ? 0 : 1);
}
