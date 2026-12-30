// The icons read ahead of the launcher's first opening.

import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/icon_warmer.dart';
import 'package:hearth_shell/widgets/common.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a warmed icon is where the launcher looks for it', (t) async {
    final dir = Directory.systemTemp.createTempSync('icons');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.svg')
      ..writeAsStringSync('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8"/></svg>');
    iconsChanged();
    await t.runAsync(() => IconWarmer.warm(file.path));
    expect(svg.cache.count, 1);
    await t.runAsync(() => IconWarmer.warm('${dir.path}/gone.svg'));
    expect(svg.cache.count, 1);
  });
}
