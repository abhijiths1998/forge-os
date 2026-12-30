// A state folder for each test file: run side by side they would otherwise
// share the recovery folder, and one would clear another's work.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/files.dart';

void apart() {
  final d = Directory.systemTemp.createTempSync('foundry-state-');
  stateHome = d.path;
  tearDownAll(() {
    stateHome = null;
    if (d.existsSync()) d.deleteSync(recursive: true);
  });
}
