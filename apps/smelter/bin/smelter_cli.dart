// The command line side; the window's runner starts it for list, remove and
// inspect (linux/runner/main.cc).
import 'dart:io';

import 'package:smelter/core/base.dart';
import 'package:smelter/core/cli.dart';

Future<void> main(List<String> args) async {
  final code = await cli(args, Env.system(), out: stdout, err: stderr);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
