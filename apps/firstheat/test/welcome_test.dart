// The welcome window: it fits, the Dojo walks through, and it only teaches
// shortcuts the desktop really has.
import 'dart:io';

import 'package:firstheat/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'theme.dart';

/// The default keybinds, from the source forge.toml is written from.
Set<String> bound() {
  final rust = File('../../de/crates/forge-ipc/src/config_io.rs').readAsStringSync();
  final list = rust.substring(rust.indexOf('fn default_keybinds'), rust.indexOf('.into_iter()'));
  return {for (final m in RegExp(r'\("([^"]+)", "[^"]*"\)').allMatches(list)) m.group(1)!};
}

/// What a lesson's keycap stands for, as forge.toml writes it.
List<String> combos(String shown) => switch (shown) {
      'Super + Left / Right' => ['Super+Left', 'Super+Right'],
      'Super + 1..4' => [for (var i = 1; i <= 4; i++) 'Super+$i'],
      'Super + .' => ['Super+period'],
      _ => [shown.replaceAll(' ', '')],
    };

void main() {
  for (final size in const [Size(640, 480), Size(980, 760)]) {
    for (final dark in [false, true]) {
      testWidgets('fits at ${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}, every lesson', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        useTheme(dark: dark);
        await tester.pumpWidget(WelcomeApp(runner: (c, a, onLine) async => 0));
        expect(tester.takeException(), isNull, reason: 'welcome');
        await tester.tap(find.text('Keyboard Dojo'));
        await tester.pumpAndSettle();
        final known = bound()..add('Alt+Tab'); // the compositor's own
        for (var lesson = 1;; lesson++) {
          expect(tester.takeException(), isNull, reason: 'lesson $lesson');
          final cap = tester.widgetList<Text>(find.byType(Text)).firstWhere((t) => t.style?.fontSize == 24);
          for (final c in combos(cap.data!)) {
            expect(known, contains(c), reason: 'lesson $lesson teaches ${cap.data}');
          }
          // Readable on its card: light text on a light card is not.
          final card = tester.widget<Container>(find.ancestor(of: find.text(cap.data!), matching: find.byType(Container)).first);
          final back = Color.alphaBlend((card.decoration! as BoxDecoration).color!, dark ? Colors.black : Colors.white);
          final a = back.computeLuminance(), b = Color.alphaBlend(cap.style!.color!, back).computeLuminance();
          expect(((a > b ? a : b) + .05) / ((a > b ? b : a) + .05), greaterThan(4.5), reason: 'keycap contrast');
          final next = find.widgetWithText(ElevatedButton, 'Next');
          if (tester.widget<ElevatedButton>(next).onPressed == null) break;
          await tester.ensureVisible(next);
          await tester.tap(next);
          await tester.pumpAndSettle();
        }
      });
    }
  }

  testWidgets('the assistant card only opens Mettle, and says when it is missing', (tester) async {
    useTheme(dark: true);
    var opened = 0;
    await tester.pumpWidget(WelcomeApp(
        runner: (c, a, onLine) async => 0,
        mettle: () async {
          opened++;
          return opened == 1;
        }));
    await tester.tap(find.text('Open Mettle'));
    await tester.pump();
    expect(find.textContaining('runs only on this computer'), findsOneWidget);
    await tester.tap(find.text('Open Mettle'));
    await tester.pump();
    expect(find.text("Mettle isn't installed."), findsOneWidget);
    expect(opened, 2);
  });
}
