// Every screen builds, in dark and light, at the window's size and a small one.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:stockpile/main.dart';
import 'package:stockpile/model.dart';

import 'fake.dart';
import 'theme_test.dart' show useTheme;

void main() {
  for (final dark in [true, false]) {
    for (final window in [const Size(1100, 780), const Size(960, 640)]) {
      testWidgets('the whole flow, ${dark ? 'dark' : 'light'}, ${window.width.toInt()} wide', (t) async {
        useTheme({'dark': dark});
        await t.binding.setSurfaceSize(window);
        final f = world(steam: [library()]);
        final m = Model(f, hostName: 'pc');
        await m.start();
        await t.pumpWidget(StockpileApp(backend: f, model: m));
        Future<void> tap(String text) async {
          await t.tap(find.text(text).first);
          await t.pumpAndSettle();
        }

        await tap('Projects');
        await tap('SSD');
        await tap('Look through these');
        expect(find.text('Keep your Steam games in the backup?'), findsOneWidget);
        await tap('Only the saves');
        expect(find.text('Git projects'), findsOneWidget);
        await tap('Junk');
        await tap('Steam');
        await tap('Other folders');
        await tap('Check');
        expect(find.text('Check before it starts'), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(find.text('Here is what was found'), findsOneWidget);
        await tap('Check');
        await tap('Start the backup');
        expect(find.text('Your backup is finished'), findsOneWidget);
        await tap('Settings');
        await tap('Restore');
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      });
    }
  }
}
