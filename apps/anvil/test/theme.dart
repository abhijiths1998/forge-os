// The apps take light or dark from the desktop's theme.json: hand them one
// of our own instead of the user's.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

base class _Theme extends IOOverrides {
  _Theme(this.path);
  final String path;

  @override
  File createFile(String p) => super.createFile(p.endsWith('/forge/theme.json') ? path : p);
}

void useTheme({required bool dark}) {
  final dir = Directory.systemTemp.createTempSync('theme_test_');
  final file = File('${dir.path}/theme.json')..writeAsStringSync('{"dark": $dark}');
  final before = IOOverrides.current;
  IOOverrides.global = _Theme(file.path);
  addTearDown(() {
    IOOverrides.global = before;
    dir.deleteSync(recursive: true);
  });
  expect(ForgePalette.current().dark, dark);
}
