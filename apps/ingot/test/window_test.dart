// The window at its usual size and a small one, light and dark, on a folder
// with awkward contents.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ingot/main.dart';

import 'helpers.dart';
import 'theme.dart';

void main() {
  final root = useSandbox();

  for (final size in const [Size(720, 480), Size(1010, 640)]) {
    for (final dark in [false, true]) {
      testWidgets('icons, list and trash fit at ${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        useTheme(dark: dark);
        final d = folder('${root()}/${'a very long folder name ' * 4}').path;
        folder('$d/folder');
        file('$d/${'n' * 200}.txt');
        file('$d/plain');

        Future<void> wait() async {
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
            await tester.pump(const Duration(milliseconds: 40));
          }
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(FilesApp(start: d));
        await wait();
        expect(find.text('plain'), findsOneWidget);
        for (final key in ['1', '2']) {
          await tester.tap(find.byTooltip('View'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(key == '1' ? 'Icons' : 'List'));
          await wait();
        }
        await tester.ensureVisible(find.text('Trash'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Trash'));
        await wait();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 7));
      });
    }
  }
}
