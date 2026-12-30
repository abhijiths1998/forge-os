// For test/recovery_test.dart: a second Foundry with unsaved work, holding it
// until killed. Argument: the state folder.
import 'dart:io';

import 'package:foundry/doc/files.dart';

Future<void> main(List<String> args) async {
  stateHome = args.single;
  final kept = await Recovery.create();
  kept.copyName = 'copy.odt';
  File('${kept.directory.path}/copy.odt').writeAsStringSync('unsaved words');
  await kept.describe(title: 'Theirs');
  // And one with nothing in it yet, which a run that is gone would leave too.
  final empty = await Recovery.create();
  stdout.writeln('${kept.directory.path}\t${empty.directory.path}');
  await stdin.drain<void>();
}
