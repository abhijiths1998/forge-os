// forge-notes-rec.exe: the Windows engine (see lib/engine.dart).
// Build: dart compile exe bin/forge_notes_rec.dart -o forge-notes-rec.exe
import 'dart:io';

import 'package:forge_notes/engine.dart';

Future<void> main(List<String> args) async {
  final code = await runEngine(args);
  await stdout.flush();
  exit(code);
}
