// The command-line half of `weld` (the window's runner execs this for its
// verbs, see linux/runner/main.cc).
import 'dart:io';

import 'package:weld/src/cli.dart';

Future<void> main(List<String> args) async {
  exitCode = await runCli(args);
  await stdout.flush();
  await stderr.flush();
  exit(exitCode);
}
