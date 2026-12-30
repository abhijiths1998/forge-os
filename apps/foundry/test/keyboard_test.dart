// The ribbon and the panels without a mouse, on the app itself.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/main.dart';
import 'package:foundry/ui/doc_view.dart';

/// Without an engine there is no page for the keyboard to be on.
final noEngine = !File(EngineSpec.find().binary).existsSync();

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
    }, skip: noEngine, timeout: const Timeout(Duration(minutes: 2)));
  }

  testWidgets('typing with a picture picked changes nothing, and Delete can be undone', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> wait(int ms) async {
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 200));
    }

    final dir = Directory.systemTemp.createTempSync('foundry-picked');
    addTearDown(() => dir.deleteSync(recursive: true));
    final png = File('${dir.path}/p.png')..writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP8z8DAwMDAxMDAwMDAAAAOGwEDjzs7ZwAAAABJRU5ErkJggg=='));
    await tester.pumpWidget(FoundryApp(args: const ['--slides', '--new'], engine: EngineSpec.find()));
    for (var i = 0; i < 300 && find.byType(DocView).evaluate().isEmpty; i++) {
      await wait(100);
    }
    await wait(1500);
    final s = tester.widget<DocView>(find.byType(DocView)).session;
    await tester.runAsync(() async {
      final url = await s.bring(png.path);
      await s.insertPlaced(() => s.run('.uno:InsertGraphic', {'FileName': ('string', url)}));
    });
    await wait(1500);

    // The pictures on the slide, each with the words written on it.
    Future<List<String>> pictures() async => (await tester.runAsync(() async {
          const page = {'call': ['controller', 'getCurrentPage'], 'let': 'page'};
          final n = (await s.api([page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
          final found = <String>[];
          for (var i = 0; i < n; i++) {
            final got = await s.api([
              page,
              {'call': ['page', 'getByIndex', i], 'let': 'shape'},
              {'call': ['shape', 'getShapeType'], 'let': 't'},
              {'out': {r'$ref': 't'}},
            ]);
            if (!'${got.single}'.endsWith('GraphicObjectShape')) continue;
            found.add('${(await s.api([page, {'call': ['page', 'getByIndex', i], 'let': 'shape'}, {'call': ['shape', 'getString'], 'let': 'w'}, {'out': {r'$ref': 'w'}}])).single}');
          }
          return found;
        }))!;
    Future<void> key(LogicalKeyboardKey k, [String? character]) async {
      await tester.sendKeyDownEvent(k, character: character);
      await tester.sendKeyUpEvent(k);
      await wait(500);
    }

    expect(await pictures(), ['']);
    await key(LogicalKeyboardKey.keyA, 'a');
    await key(LogicalKeyboardKey.keyB, 'b');
    await key(LogicalKeyboardKey.space, ' ');
    await key(LogicalKeyboardKey.enter);
    await key(LogicalKeyboardKey.f2);
    expect(await pictures(), ['']);
    expect(s.typing, isFalse);
    await key(LogicalKeyboardKey.delete);
    await wait(1000);
    expect(await pictures(), isEmpty);
    s.run('.uno:Undo');
    await wait(1500);
    expect(await pictures(), ['']);
    await tester.pumpWidget(const SizedBox());
    await wait(1000);
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Ctrl+M makes a new slide with the keyboard in the notes, and the keyboard goes to it', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> wait(int ms) async {
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 200));
    }

    await tester.pumpWidget(FoundryApp(args: const ['--slides', '--new'], engine: EngineSpec.find()));
    for (var i = 0; i < 300 && find.byType(TextField).evaluate().isEmpty; i++) {
      await wait(100);
    }
    await wait(1500);
    final s = tester.widget<DocView>(find.byType(DocView)).session;
    await tester.tap(find.byType(TextField));
    await wait(500);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'notes');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await wait(2000);
    expect(s.parts.length, 2);
    expect(s.part, 1);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'page');
    await tester.pumpWidget(const SizedBox());
    await wait(1000);
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 2)));
}
