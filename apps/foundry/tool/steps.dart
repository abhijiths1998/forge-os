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
  exit(failed ? 1 : 0);
}
