// The ribbon and the panels without a mouse, on the app itself.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/main.dart';

void main() {
  for (final kind in ['--slides', '--text', '--sheet']) {
    testWidgets('F10, Alt, F6 and Esc move the keyboard about ($kind)', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> wait(int ms) async {
        await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
        await tester.pump(const Duration(milliseconds: 200));
      }

      await tester.pumpWidget(FoundryApp(args: [kind, '--new'], engine: EngineSpec.find()));
      for (var i = 0; i < 300 && find.text('Home').evaluate().length < 2 && find.text('Insert').evaluate().isEmpty; i++) {
        await wait(100);
      }
      await wait(1500);
      String at() => FocusManager.instance.primaryFocus?.debugLabel ?? '';
      Future<void> key(LogicalKeyboardKey k) async {
        await tester.sendKeyEvent(k);
        await wait(100);
      }

      expect(at(), 'page');
      await key(LogicalKeyboardKey.f10);
      expect(at(), 'tab Home');
      await key(LogicalKeyboardKey.arrowRight);
      expect(at(), 'tab Insert');
      await key(LogicalKeyboardKey.enter);
      expect(at(), isNot(anyOf('page', 'tab Insert')), reason: 'on to the buttons of the tab');
      await key(LogicalKeyboardKey.escape);
      expect(at(), 'page');

      await key(LogicalKeyboardKey.altLeft);
      expect(at(), 'tab Insert', reason: 'Alt alone');
      await key(LogicalKeyboardKey.altLeft);
      expect(at(), 'page', reason: 'Alt again');

      // Alt with another key, or with the pointer, is not Alt alone.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await wait(100);
      expect(at(), 'page', reason: 'Alt+Tab');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.tapAt(const Offset(1399, 899));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await wait(100);
      expect(at(), isNot(startsWith('tab ')), reason: 'Alt and a click');

      // F6 goes round and comes back; the ribbon is on the way, and in a
      // presentation so are the slides and the notes.
      final seen = <String>[];
      for (var i = 0; i < 8; i++) {
        await key(LogicalKeyboardKey.f6);
        final now = at();
        seen.add(now);
        if (now == 'page') break;
      }
      expect(seen.last, 'page', reason: '$seen');
      expect(seen.first, startsWith('tab '), reason: '$seen');
      if (kind == '--slides') expect(seen, contains('notes'), reason: '$seen');
      expect(seen.length, greaterThanOrEqualTo(kind == '--slides' ? 5 : 3), reason: '$seen');

      await tester.pumpWidget(const SizedBox());
      await wait(1000);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
