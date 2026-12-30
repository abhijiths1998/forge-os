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
        // Answered as a person would, once the box is up.
        if (ev['style'] == 'warning') Future<void>.delayed(const Duration(milliseconds: 300), () => e.send(['box', ev['window']!, answer]));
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
