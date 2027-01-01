import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:striker/core.dart';
import 'package:striker/panel.dart';

class FakeCore implements Core {
  final controller = StreamController<Map<String, dynamic>>(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  void send(Map<String, Object?> message) => sent.add(message);

  @override
  void close() {}

  void card(Map<String, dynamic> c) => controller.add({'type': 'card', 'card': c});
}

Map<String, dynamic> change({int id = 2, String state = 'done', bool undoable = true, String note = ''}) =>
    {'id': id, 'title': 'Appearance', 'from': 'Dark', 'to': 'Light', 'note': note, 'state': state, 'undoable': undoable};

void main() {
  late FakeCore core;
  var closed = 0;

  Future<void> show(WidgetTester tester, {bool dark = true}) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    core = FakeCore();
    closed = 0;
    final p = ForgePalette.of(forgeGlass.copyWith(dark: dark));
    await tester.pumpWidget(MaterialApp(theme: p.materialTheme(), home: Scaffold(body: Panel(core: core, palette: p, onClose: () => closed++))));
    await tester.pump();
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
  }

  testWidgets('a request is sent, its card shows from and to, and Undo asks for that card', (tester) async {
    await show(tester);
    expect(find.text('What should I change?'), findsOneWidget);
    await ask(tester, 'light mode');
    expect(core.sent.last, {'type': 'ask', 'text': 'light mode'});
    core.card(change());
    core.controller.add({'type': 'done'});
    await tester.pump();
    expect(find.textContaining('Dark  →  Light'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    expect(core.sent.last, {'type': 'undo', 'card': 2});
    core.card(change(state: 'undone', undoable: false, note: 'Put back.'));
    await tester.pump();
    expect(find.text('Undo'), findsNothing);
    expect(find.text('Put back.'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
  });

  testWidgets('a disruptive change asks, and both answers go back', (tester) async {
    await show(tester);
    core.card({'id': 5, 'title': 'Turn Wi-Fi off?', 'state': 'pending', 'undoable': false});
    await tester.pump();
    await tester.tap(find.text('Yes'));
    expect(core.sent.last, {'type': 'confirm', 'card': 5, 'yes': true});
    await tester.tap(find.text('No'));
    expect(core.sent.last, {'type': 'confirm', 'card': 5, 'yes': false});
  });

  testWidgets('the answer streams and is marked', (tester) async {
    await show(tester);
    await ask(tester, 'what is a workspace');
    core.controller.add({'type': 'thinking'});
    await tester.pump();
    expect(find.textContaining('Thinking'), findsOneWidget);
    core.controller.add({'type': 'chunk', 'text': 'Another '});
    core.controller.add({'type': 'chunk', 'text': 'desktop.'});
    core.controller.add({'type': 'message', 'kind': 'warn', 'text': 'It may be wrong.'});
    core.controller.add({'type': 'done'});
    await tester.pump();
    expect(find.text('Another desktop.'), findsOneWidget);
    expect(find.text('It may be wrong.'), findsOneWidget);
    expect(find.textContaining('Thinking'), findsNothing);
  });

  testWidgets('an answer that needs the web has a button that takes the question to the assistant', (tester) async {
    await show(tester);
    await ask(tester, 'weather in Lisbon tomorrow?');
    core.controller.add({'type': 'chunk', 'text': "I can't look that up here."});
    core.controller.add({'type': 'message', 'kind': 'web', 'text': 'This needs the web.'});
    core.controller.add({'type': 'done'});
    await tester.pump();
    await tester.tap(find.text('Look it up'));
    expect(core.sent.last, {
      'type': 'continue',
      'turns': [
        {'role': 'user', 'text': 'weather in Lisbon tomorrow?'},
      ],
    });
  });

  testWidgets('keyboard: Esc stops a request, then closes; Ctrl+Z undoes', (tester) async {
    await show(tester);
    await ask(tester, 'hmm');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(core.sent.last, {'type': 'cancel'});
    expect(closed, 0);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(closed, 1);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(core.sent.last, {'type': 'undo'});
  });

  testWidgets('history fills in above, light and dark lay out without overflow', (tester) async {
    for (final dark in [true, false]) {
      await show(tester, dark: dark);
      expect(core.sent.first, {'type': 'history'});
      core.controller.add({
        'type': 'history',
        'cards': [
          for (var i = 1; i < 30; i++) change(id: i, note: 'A long note ' * 8),
        ],
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
