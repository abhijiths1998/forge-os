// A warning box answered at once and long after it opened, both ways, over
// and over (five minutes):
//   FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/boxes.dart [times]
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:foundry/engine/engine.dart';

import 'coverage.dart';

Future<void> main(List<String> args) async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final times = args.isEmpty ? 5 : int.parse(args.first);
  final d = await Doc.blank('xlsx');
  final e = d.engine;
  const sheet = {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'};
  const a1 = {'call': ['\$sheet', 'getCellRangeByName', 'A1'], 'let': 'c'};
  await e.api([
    sheet,
    a1,
    {'get': ['\$c', 'Validation'], 'let': 'v'},
    {'set': ['\$v', 'Type', 'LIST']},
    {'call': ['\$v', 'setFormula1', '"Yes";"No"']},
    {'set': ['\$v', 'ShowErrorMessage', true]},
    {'set': ['\$v', 'ErrorAlertStyle', 'WARNING']},
    {'set': ['\$c', 'Validation', {'\$ref': 'v'}]},
  ]);
  Completer<Map<String, Object?>>? box, answered;
  e.events.listen((ev) {
    if (ev['ev'] == 'box') box?.complete(ev);
    if (ev['ev'] == 'answered') answered?.complete(ev);
  });
  var failed = 0;
  for (final wait in [0, 2, 5, 20]) {
    for (final keep in [1, 0]) {
      var right = 0;
      for (var i = 0; i < times; i++) {
        await e.api([sheet, a1, {'call': ['\$c', 'setString', 'Yes']}]);
        d.go('A1');
        await d.wait(200);
        box = Completer();
        answered = Completer();
        for (final c in 'zz'.codeUnits) {
          d.key(512 + c - 97, c);
        }
        d.key(1280, 13);
        try {
          final b = await box.future.timeout(const Duration(seconds: 5));
          await Future<void>.delayed(Duration(seconds: wait));
          e.send(['box', b['window']!, keep]);
          final said = await answered.future.timeout(const Duration(seconds: 5));
          await d.wait(200);
          final now = (await e.api([sheet, a1, {'call': ['\$c', 'getString'], 'let': 's'}, {'out': {'\$ref': 's'}}])).first;
          if (now == (keep == 1 ? 'zz' : 'Yes') && said['kept'] == (keep == 1)) {
            right++;
          } else {
            print('  got "$now", told kept=${said['kept']}');
          }
        } on TimeoutException {
          print('  no box, or no word back');
        }
      }
      failed += times - right;
      print('${right == times ? 'ok  ' : 'FAIL'} after $wait s, ${keep == 1 ? 'keep' : 'change back'}: $right of $times');
    }
  }
  await d.close();
  exit(failed == 0 ? 0 : 1);
}
