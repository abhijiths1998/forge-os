// Opens Office files and saves them again, with nothing changed and after one
// small edit, and says what is in the first that is not in the second. A loss
// passes only if the unchanged save shows it too: that save is what the app
// compares on opening, so that it can warn before the first save.
//
//   FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine dart run tool/fidelity.dart [files…]
import 'dart:io';

import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/engine/engine.dart';

import 'corpus.dart';
import 'coverage.dart';

Future<void> main(List<String> args) async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final made = Directory.systemTemp.createTempSync('corpus-');
  final files = [...args];
  if (files.isEmpty) {
    docx('${made.path}/hand.docx');
    docx('${made.path}/hand.docm', macros: true);
    xlsx('${made.path}/hand.xlsx');
    xlsx('${made.path}/hand.xlsm', macros: true);
    pptx('${made.path}/hand.pptx');
    pptx('${made.path}/hand.pptm', macros: true);
    // The same after LibreOffice has written them itself.
    for (final ext in ['docx', 'xlsx', 'pptx']) {
      final d = await _open('${made.path}/hand.$ext');
      (await d.save()).copySync('${made.path}/office.$ext');
      await d.close();
    }
    files.addAll([for (final n in ['hand.docx', 'hand.docm', 'office.docx', 'hand.xlsx', 'hand.xlsm', 'office.xlsx', 'hand.pptx', 'hand.pptm', 'office.pptx']) '${made.path}/$n']);
  }

  var silent = 0;
  for (final file in files) {
    final name = file.split('/').last, ext = name.split('.').last.toLowerCase();
    final original = inventory(File(file).readAsBytesSync());
    if (original == null) {
      print('$name: not a zip, cannot be compared');
      continue;
    }
    Future<List<String>> pass(bool edit) async {
      final d = await _open(file);
      if (edit) await _edit(d, ext);
      final saved = await d.save();
      saved.copySync('${made.path}/${edit ? 'edited' : 'same'}-$name');
      final after = inventory(saved.readAsBytesSync())!;
      await d.close();
      return losses(original, after);
    }

    final same = await pass(false), edited = await pass(true);
    final missed = edited.where((l) => !same.contains(l)).toList();
    silent += missed.length;
    print('$name\n  unchanged save loses: ${same.isEmpty ? 'nothing' : same.join('; ')}');
    if (missed.isNotEmpty) print('  NOT WARNED, lost only after an edit: ${missed.join('; ')}');
  }
  print('${files.length} files, $silent losses the app would not warn of. Written in ${made.path}');
  exit(silent == 0 ? 0 : 1);
}

Future<Doc> _open(String file) async {
  final ext = file.split('.').last.toLowerCase();
  final work = Directory.systemTemp.createTempSync('fidelity-');
  File(file).copySync('${work.path}/in.$ext');
  final d = await Doc.open('in.$ext', ext, dir: work);
  await d.wait(1500);
  return d;
}

/// One word typed, or one cell filled, away from everything else.
Future<void> _edit(Doc d, String ext) async {
  if (ext.startsWith('x')) {
    d.cell('H1', 'edited');
  } else if (ext.startsWith('d')) {
    d.type('edited ');
  } else {
    d.uno('.uno:InsertPage');
  }
  await d.wait(800);
}
