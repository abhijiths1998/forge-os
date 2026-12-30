// The general step (Engine.api) and its traps, on real boxed engines:
//   FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/steps.dart
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:foundry/engine/engine.dart';

import 'coverage.dart';

var failed = false;
void check(String what, bool ok) {
  print('${ok ? 'ok  ' : 'FAIL'} $what');
  failed |= !ok;
}

Future<void> main() async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final d = await Doc.blank('xlsx');
  final e = d.engine;
  const sheet = {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'};
  Map<String, Object?> cell(String at) => {'call': ['\$sheet', 'getCellRangeByName', at], 'let': 'c'};

  // A user's words that look like the request's own marks are words.
  try {
    final r = await e.api([
      sheet,
      cell('A1'),
      {'call': ['\$c', 'setString', '\$total']},
      {'call': ['\$c', 'setString', '\$c']},
      {'call': ['\$c', 'getString'], 'let': 's'},
      {'out': {'\$ref': 's'}},
      {'out': '\$sheet'},
    ], undo: 'words');
    check('text starting with a dollar stays text (got $r)', r.length == 2 && r[0] == '\$c' && r[1] == '\$sheet');
  } catch (err) {
    check('text starting with a dollar stays text ($err)', false);
  }
  try {
    await e.api([
      sheet,
      cell('B1'),
      {'call': ['doc', 'getNumberFormats'], 'let': 'f'},
      {'call': ['\$f', 'addNew', '\$#,##0.00', {'\$struct': 'com.sun.star.lang.Locale', 'Language': 'en', 'Country': 'US'}], 'let': 'k'},
      {'set': ['\$c', 'NumberFormat', {'\$ref': 'k'}]},
    ], undo: 'format');
    check('a dollar number format is set', true);
  } catch (err) {
    check('a dollar number format is set ($err)', false);
  }

  // A request that fails must not take back the person's own last edit.
  d.cell('C1', 'mine');
  await d.wait(500);
  Future<Object?> c1() async => (await e.api([sheet, cell('C1'), {'call': ['\$c', 'getString'], 'let': 's'}, {'out': {'\$ref': 's'}}])).firstOrNull;
  for (final (what, ops) in [
    ('before changing anything', [sheet, {'call': ['\$sheet', 'noSuchThing']}]),
    ('after a change', [sheet, cell('D1'), {'call': ['\$c', 'setString', 'half']}, {'call': ['\$sheet', 'noSuchThing']}]),
  ]) {
    try {
      await e.api(ops, undo: 'fails');
      check('a bad request fails', false);
    } on StepError catch (_) {}
    final kept = await c1();
    check('failing $what keeps the person\'s edit (C1 "$kept")', kept == 'mine');
  }
  final d1 = await e.api([sheet, cell('D1'), {'call': ['\$c', 'getString'], 'let': 's'}, {'out': {'\$ref': 's'}}]);
  check('and takes back its own half (D1 "${d1.first}")', d1.first == '');
  e.uno('.uno:Redo');
  await d.wait(500);
  final again = await e.api([sheet, cell('D1'), {'call': ['\$c', 'getString'], 'let': 's'}, {'out': {'\$ref': 's'}}]);
  check('which Redo does not bring back (D1 "${again.first}")', again.first == '');

  await d.close();
  await entryRules();
  await undoing();
  await manySheets();
  exit(failed ? 1 : 0);
}

/// A value an entry rule turns down: the box is told in the rule's words, the
/// value refused or kept as its style says, and the formula bar goes on.
Future<void> entryRules() async {
  for (final (style, answer, kept) in [('STOP', 0, ''), ('INFO', 0, 'abc'), ('WARNING', 0, ''), ('WARNING', 1, 'abc')]) {
    final d = await Doc.blank('xlsx');
    final e = d.engine;
    const sheet = {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'};
    Map<String, Object?> cell(String at) => {'call': ['\$sheet', 'getCellRangeByName', at], 'let': 'c'};
    Future<Object?> read(String at) async => (await e.api([sheet, cell(at), {'call': ['\$c', 'getString'], 'let': 's'}, {'out': {'\$ref': 's'}}])).firstOrNull;
    await e.api([
      sheet,
      cell('A1'),
      {'get': ['\$c', 'Validation'], 'let': 'v'},
      {'set': ['\$v', 'Type', 'LIST']},
      {'call': ['\$v', 'setFormula1', '"Yes";"No"']},
      {'set': ['\$v', 'ShowErrorMessage', true]},
      {'set': ['\$v', 'ErrorAlertStyle', style]},
      {'set': ['\$v', 'ErrorTitle', 'My title']},
      {'set': ['\$v', 'ErrorMessage', 'Pick yes or no']},
      {'set': ['\$c', 'Validation', {'\$ref': 'v'}]},
    ]);
    Map<String, Object?>? box;
    final cursor = <String>[];
    e.events.listen((ev) {
      if (ev['ev'] == 'box') {
        box = ev;
        // At once; tool/boxes.dart answers late, over and over.
        if (ev['style'] == 'warning') e.send(['box', ev['window']!, answer]);
      }
      if (ev['ev'] == 'cb' && ev['type'] == 34) cursor.add('${ev['data']}');
    });
    Future<void> enter() async {
      for (final c in 'abc'.codeUnits) {
        d.key(512 + c - 97, c);
      }
      d.key(1280, 13);
      await d.wait(1200);
    }

    d.go('A1');
    await d.wait(400);
    await enter();
    final what = '$style${style == 'WARNING' ? (answer == 1 ? ', kept' : ', not kept') : ''}';
    check('$what: the box says the rule\'s words', box?['title'] == 'My title' && box?['text'] == 'Pick yes or no');
    final a1 = await read('A1');
    check('$what: A1 is "$a1"', a1 == kept);
    cursor.clear();
    d.go('C3');
    await d.wait(600);
    check('$what: the cursor is still told (${cursor.lastOrNull})', cursor.lastOrNull == 'C3');
    // Saving must not bring the dead silent mode back.
    await d.save();
    box = null;
    d.go('A1');
    await d.wait(400);
    await enter();
    d.go('D4');
    await d.wait(600);
    check('$what: the same after saving', box != null && cursor.lastOrNull == 'D4');
    await d.close();
  }

  // Any other box a sheet would open is turned down, and nothing sticks.
  final d = await Doc.blank('xlsx');
  final cursor = <String>[];
  d.engine.events.listen((ev) {
    if (ev['ev'] == 'cb' && ev['type'] == 34) cursor.add('${ev['data']}');
  });
  d.uno('.uno:Protect');
  await d.wait(800);
  d.key(512, 97);
  await d.wait(800);
  d.go('B2');
  await d.wait(600);
  check('a protected cell\'s box leaves the sheet working (${cursor.lastOrNull})', cursor.lastOrNull == 'B2');
  await d.close();
}

/// Every step that changes a document is one entry in Undo's list: one Undo
/// takes it all back and one Redo brings it again. Text and sheets as the app
/// undoes them (Repair: a step's edits belong to another view); slides through
/// XUndoManager, as .uno:Undo leaves such entries alone there.
Future<void> undoing() async {
  Future<void> one(String what, String ext, Future<void> Function(Doc) setUp, Future<void> Function(Doc) act, Future<Object?> Function(Doc) state) async {
    final d = await Doc.blank(ext);
    Future<String> now() async => '${await state(d)}';
    Future<void> press(String which) async {
      if (ext == 'pptx') {
        await d.engine.api([
          {'call': ['doc', 'getUndoManager'], 'let': 'u'},
          {'call': ['\$u', which.toLowerCase()]},
        ]);
      } else {
        d.uno('.uno:$which', {'Repair': ('boolean', true)});
      }
      await d.wait(600);
    }

    try {
      await setUp(d);
      await d.wait(800);
      final before = await now();
      await act(d);
      await d.wait(500);
      final after = await now();
      await press('Undo');
      final undone = await now();
      await press('Redo');
      final redone = await now();
      check('$what: one Undo takes it back, one Redo brings it again', before != after && undone == before && redone == after);
    } catch (e) {
      check('$what: undo ($e)', false);
    }
    await d.close();
  }

  Future<Object?> of(Doc d, String get, [String ask = 'getCount']) async => (await d.engine.api([
        {'call': ['doc', get], 'let': 'a'},
        {'call': ['\$a', ask], 'let': 'n'},
        {'out': {'\$ref': 'n'}},
      ])).first;
  Future<void> chart(Doc d) async {
    d.uno('.uno:InsertObjectChart');
    await d.wait(1500);
    d.key(1281);
    d.key(1281);
  }

  Future<String> saved(Doc d, String part) async => parts(await d.save(), part);
  Future<void> words(Doc d) async => d.type('teh words');
  await one('toc', 'docx', (d) async => heading(d, 'A'), (d) => d.engine.step('toc'), (d) => of(d, 'getDocumentIndexes'));
  await one('equation', 'docx', words, (d) => d.engine.step('equation', ['a^2']), (d) => of(d, 'getEmbeddedObjects', 'getElementNames'));
  await one('page colour', 'docx', words, (d) => d.engine.step('pagecolour', [255]), (d) async => (await saved(d, body)).contains('w:background'));
  await pageColourKeepsHistory();
  await watermarkUndoes();
  await afterACaption();
  await typingAfterRedo();
  await one('caption', 'docx', words, (d) => d.engine.step('caption.add', ['Figure', 'A']), (d) => d.engine.step('captions'));
  await one('cross-reference', 'docx', (d) async {
    await words(d);
    await d.engine.step('caption.add', ['Figure', 'A']);
  }, (d) => d.engine.step('crossref', [0]), (d) async => (await saved(d, body)).contains('REF Ref_Figure'));
  await one('shape', 'docx', words, (d) => d.engine.step('shape', ['textbox', 'BOX']), (d) async => (await saved(d, body)).contains('BOX'));
  await one('merge field', 'docx', words, (d) => d.engine.step('mergefield', ['Name']), (d) async => (await saved(d, body)).contains('MERGEFIELD'));
  await one('respell', 'docx', words, (d) => d.engine.step('respell', ['teh', 'the']), (d) async => (await saved(d, body)).contains('>the '));
  await one('pivot table', 'xlsx', table, (d) => d.engine.step('pivot.make', [0, -1, 1, 'Sum']), (d) => of(d, 'getSheets'));
  await one('chart in text', 'docx', chart, (d) => d.engine.step('chart.set', ['Pie', '', '']), (d) async => (await d.engine.step('chart.get')).first);
  await one('chart in a sheet', 'xlsx', (d) async {
    await table(d);
    await chart(d);
  }, (d) => d.engine.step('chart.set', ['Pie', 'A1:B3', '']), (d) async => (await d.engine.step('chart.get')).take(2).join(' '));
  await one('chart on a slide', 'pptx', chart, (d) => d.engine.step('chart.set', ['Pie', '', '\tS\nN\t41']), (d) async => (await d.engine.step('chart.get')).join(' '));
  await one('animation', 'pptx', (d) async => d.uno('.uno:BasicShapes.rectangle'), (d) => d.engine.step('anim.add', ['fade']), (d) => d.engine.step('anim.list'));
}

/// Saving several sheets as CSV opens a box of LibreOffice's own, which the
/// engine answers: the save must finish, and write the sheet in view.
Future<void> manySheets() async {
  final d = await Doc.blank('xlsx');
  d.cell('A1', 'first');
  d.uno('.uno:Insert', {'Index': ('unsigned short', 2), 'Name': ('string', 'Second')});
  await d.wait(600);
  for (final n in [1, 2]) {
    try {
      final file = await d.save('csv').timeout(const Duration(seconds: 30));
      check('a workbook of two sheets saves as CSV (time $n)', file.existsSync() && file.lengthSync() > 0);
    } catch (e) {
      check('a workbook of two sheets saves as CSV (time $n: $e)', false);
    }
  }
  await d.close();
}

/// Setting a page style empties LibreOffice's Undo list unless it is told not
/// to record: what was typed before a page colour can still be undone.
Future<void> pageColourKeepsHistory() async {
  final d = await Doc.blank('docx');
  d.type('typed');
  await d.wait(600);
  await d.engine.step('pagecolour', [255]);
  for (var i = 0; i < 3; i++) {
    d.uno('.uno:Undo', {'Repair': ('boolean', true)});
    await d.wait(500);
  }
  check('typing done before a page colour can still be undone', !parts(await d.save(), body).contains('typed'));
  await d.close();
}

/// LibreOffice empties Undo for a watermark; the watermark itself must still
/// undo and redo, and what is typed afterwards too, without crashing.
Future<void> watermarkUndoes() async {
  final d = await Doc.blank('docx');
  d.type('typed');
  await d.wait(600);
  await d.engine.step('watermark', ['DRAFT']);
  d.type(' later');
  await d.wait(600);
  Future<String> after(String how, int times) async {
    for (var i = 0; i < times; i++) {
      d.uno('.uno:$how', {'Repair': ('boolean', true)});
      await d.wait(500);
    }
    return parts(await d.save(), r'word/(document|header\d*)\.xml');
  }

  var x = await after('Undo', 4);
  check('a watermark and what was typed after it undo', !x.contains('PowerPlusWaterMark') && !x.contains('later') && x.contains('typed'));
  x = await after('Redo', 4);
  check('and come back', x.contains('PowerPlusWaterMark') && x.contains('later'));
  await d.engine.step('watermark', ['']);
  x = await after('Undo', 1);
  check('taking a watermark away undoes', x.contains('string="DRAFT"'));
  await d.close();
}

/// Redo used to leave the equation picked: the next letters went into the
/// formula, and the page was not painted again.
Future<void> typingAfterRedo() async {
  final d = await Doc.blank('docx');
  d.type('a');
  d.uno('.uno:InsertPara');
  await d.wait(400);
  await d.engine.step('equation', ['a over b']);
  await d.wait(1000);
  for (final how in ['Undo', 'Redo']) {
    d.uno('.uno:$how', {'Repair': ('boolean', true)});
    await d.wait(600);
  }
  d.key(512 + 25, 122); // z, as the keyboard sends it
  d.key(512 + 25, 122);
  await d.wait(800);
  final x = parts(await d.save(), body);
  check('what is typed after redoing an equation is text, not formula',
      RegExp(r'<w:t(?: [^>]*)?>[^<]*zz', caseSensitive: false).hasMatch(x) && !RegExp(r'<m:t[^>]*>[^<]*z', caseSensitive: false).hasMatch(x) && x.contains('<m:oMath'));
  await d.close();
}

Future<void> afterACaption() async {
  final d = await Doc.blank('docx');
  d.type('a');
  await d.wait(400);
  await d.engine.step('caption.add', ['Figure', 'A']);
  d.uno('.uno:InsertPara');
  d.type('after');
  await d.wait(600);
  final x = parts(await d.save(), body);
  final last = x.substring(x.lastIndexOf('<w:p>'));
  check('the line after a caption is body text', last.contains('after') && !last.contains('Caption'));
  for (var i = 0; i < 4; i++) {
    d.uno('.uno:Undo', {'Repair': ('boolean', true)});
    await d.wait(500);
  }
  check('and typing before the caption still undoes', !parts(await d.save(), body).contains('<w:t>a</w:t>'));
  await d.close();
}
