// etch-rec.exe: the Windows engine (see lib/engine.dart).
// Build: dart compile exe bin/etch_rec.dart -o etch-rec.exe
import 'dart:async';
import 'dart:io';

import 'package:etch/engine.dart';

Future<void> main(List<String> args) async {
  var code = 1;
  // Writing to a console that isn't there (the detached "process" run) must
  // not crash the work in progress.
  await runZonedGuarded(() async {
    code = await runEngine(args);
  }, (e, s) {});
  try {
    await stdout.flush();
  } catch (_) {}
  exit(code);
}
