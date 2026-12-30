// A theme is the slides', never the speaker notes': their words are saved with
// the colour they had, or none. LibreOffice writes automatic colour as the last
// slide would need it, so after a dark theme notes came out white, and printed
// as nothing on their page.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/themes.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';
import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> pause([int ms = 800]) => Future<void>.delayed(Duration(milliseconds: ms));

/// The colours written on the words of each notes page, by their words, and on
/// the notes master under "master".
Map<String, Set<String>> colours(String path) {
  final zip = Zip.read(File(path).readAsBytesSync())!;
  final out = <String, Set<String>>{};
  for (final part in zip.names.where((n) => n.endsWith('.xml') && (n.startsWith('ppt/notesSlides/') || n.startsWith('ppt/notesMasters/')))) {
    final xml = zip.text(part)!;
    for (final m in RegExp(r'<a:r>(.*?)</a:r>|<a:endParaRPr\b(.*?)</a:endParaRPr>', dotAll: true).allMatches(xml)) {
      final run = m[0]!;
      final words = RegExp(r'<a:t>([^<]*)</a:t>').firstMatch(run)?[1];
      final colour = RegExp(r'<a:solidFill><a:srgbClr val="(\w+)"').firstMatch(run)?[1];
      final key = part.startsWith('ppt/notesMasters/') ? 'master' : words ?? 'end';
      (out[key] ??= {}).add(colour?.toUpperCase() ?? 'none');
    }
  }
  return out;
}

/// Whether LibreOffice, on its own, prints the notes pages [written] of the
/// file with dark words under the slide.
Future<void> printsDark(String file, String dir, List<int> written) async {
  final made = Directory(dir).createTempSync('pages');
  final office = await Process.run('soffice', [
    '-env:UserInstallation=file://$dir/profile', '--headless', '--convert-to',
    'pdf:impress_pdf_Export:{"ExportNotesPages":{"type":"boolean","value":"true"},"ExportOnlyNotesPages":{"type":"boolean","value":"true"}}',
    '--outdir', made.path, file,
  ]);
  final name = file.split('/').last.replaceAll('.pptx', '.pdf');
  expect(File('${made.path}/$name').existsSync(), isTrue, reason: '${office.stderr}');
  final r = await Process.run('pdftoppm', ['-r', '40', '-gray', '${made.path}/$name', '${made.path}/p']);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  final images = made.listSync().whereType<File>().where((f) => f.path.endsWith('.pgm')).toList()..sort((a, b) => a.path.compareTo(b.path));
  expect(images.length, greaterThan(written.last));
  for (final (i, image) in images.indexed) {
    if (!written.contains(i)) continue;
    final bytes = image.readAsBytesSync();
    // "P5 width height 255" and the pixels.
    var at = 0, fields = 0;
    final head = <String>[''];
    while (fields < 4) {
      final c = String.fromCharCode(bytes[at++]);
      if (c.trim().isEmpty) {
        fields++;
        head.add('');
      } else {
        head.last += c;
      }
    }
    final width = int.parse(head[1]), height = int.parse(head[2]);
    var dark = 0;
    for (var y = (height * .46).round(); y < (height * .9).round(); y++) {
      for (var x = 0; x < width; x++) {
        if (bytes[at + y * width + x] < 120) dark++;
      }
    }
    expect(dark, greaterThan(10), reason: 'the notes printed on page ${i + 1}');
  }
}

Future<void> redden(DocSession s, int slide) => s.api([
      {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
      {'call': ['pages', 'getByIndex', slide], 'let': 'page'},
      {'call': ['page', 'getNotesPage'], 'let': 'notes'},
      {'call': ['notes', 'getByIndex', 1], 'let': 'shape'},
      {'set': ['shape', 'CharColor', 0xff0000]},
    ]);

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-notes-colour');
  tearDownAll(() => dir.deleteSync(recursive: true));
  final spec = EngineSpec(binary: binary.absolute.path);

  Future<DocSession> open([String? source]) async {
    final s = await DocSession.open(spec, kind: DocKind.slides, source: source);
    await pause(2000);
    return s;
  }

  /// As a person's words, none with a colour but the red ones.
  void plain(String path, Map<String, bool> words, String reason) {
    final found = colours(path);
    for (final MapEntry(key: w, value: red) in words.entries) {
      expect(found[w], {red ? 'FF0000' : 'none'}, reason: '$w, $reason');
    }
    expect(found['master']!.difference({'none'}), isEmpty, reason: 'the notes master, $reason');
    final zip = Zip.read(File(path).readAsBytesSync())!;
    final theme = RegExp(r'theme/[^"]+').firstMatch(zip.text('ppt/notesMasters/_rels/notesMaster1.xml.rels')!)![0]!;
    expect(zip.text('ppt/$theme'), contains('<a:dk1><a:srgbClr val="000000"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>'), reason: reason);
  }

  test('every theme leaves the notes as they were, in a deck read again', () async {
    var s = await open();
    final base = '${dir.path}/base.pptx';
    for (var i = 0; i < 3; i++) {
      s.run('.uno:InsertPage');
      await s.settled();
    }
    await s.step('notes.set', [0, 'plain words'], true);
    await s.step('notes.set', [1, 'red words'], true);
    await redden(s, 1);
    expect(await s.save(base), isNull);
    await s.close();
    const words = {'plain words': false, 'red words': true};
    plain(base, words, 'as made');

    for (final theme in slideThemes.keys) {
      s = await open(base);
      try {
        await s.applyTheme(theme);
        final to = '${dir.path}/$theme.pptx';
        expect(await s.save(to), isNull);
        plain(to, words, theme);
        await s.stepBack();
        expect(await s.save(to), isNull);
        plain(to, words, '$theme, undone');
      } finally {
        await s.close();
      }
    }

    // Changed several times, typed before and after, on an old slide's empty
    // place and on a new slide; then read again and changed back.
    final many = '${dir.path}/many.pptx';
    s = await open(base);
    await s.applyTheme('Midnight');
    await s.step('notes.set', [2, 'typed after'], true);
    await s.applyTheme('Forest');
    s.setPart(3);
    s.run('.uno:InsertPage');
    await s.settled();
    await s.step('notes.set', [4, 'on a new slide'], true);
    const all = {...words, 'typed after': false, 'on a new slide': false};
    expect(await s.save(many), isNull);
    plain(many, all, 'typed under dark themes');
    await s.close();
    await printsDark(many, dir.path, const [0, 1, 2, 4]);
    s = await open(many);
    await s.applyTheme('Office');
    await s.applyTheme('Midnight');
    expect(await s.save(many), isNull);
    plain(many, all, 'read and themed again');
    await s.close();
    await printsDark(many, dir.path, const [0, 1, 2, 4]);
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 8)));

  test('notes of a PowerPoint file stay without a colour under a dark theme', () async {
    final from = '${dir.path}/from.pptx', to = '${dir.path}/themed.pptx';
    pptx(from);
    final s = await open(from);
    try {
      await s.applyTheme('Midnight');
      expect(await s.save(to), isNull);
      plain(to, const {'Say this aloud': false}, 'Midnight');
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 4)));
}
