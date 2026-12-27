// The window: what it lists and that removing says what it deletes.
import 'dart:io';

import 'package:diecast/core/store.dart';
import 'package:diecast/core/urls.dart';
import 'package:diecast/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

void main() {
  late Directory temp;
  late Store store;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('diecast-ui');
    store = Store({'HOME': temp.path, 'PATH': ''});
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<void> start(WidgetTester tester, [ForgePalette? p]) async {
    tester.view.physicalSize = const Size(1060, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DiecastApp(store: store, palette: p ?? ForgePalette.of(forgeGlass)));
    await tester.pumpAndSettle();
  }

  testWidgets('a first start offers suggestions and says no browser', (tester) async {
    await start(tester);
    expect(find.text('Gmail'), findsOneWidget);
    expect(find.textContaining('No browser'), findsOneWidget);
    expect(find.byKey(const ValueKey('save')), findsNothing);
  });

  testWidgets('a refused address says why', (tester) async {
    await start(tester);
    await tester.enterText(find.byKey(const ValueKey('address')), 'http://example.com');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.textContaining('plain http'), findsOneWidget);
    expect(find.text('Use it anyway'), findsOneWidget);
  });

  testWidgets('remove lists the paths and can keep the data; keyboard', (tester) async {
    final app = store.add(name: 'Chat', url: normaliseUrl('chat.example.com'), shared: false);
    Directory(store.profile(app.id)).createSync(recursive: true);
    await start(tester);
    await tester.tap(find.text('Remove…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('in ~/.local/share:'), findsOneWidget);
    expect(find.textContaining('diecast/profiles/chat/'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('keep')));
    await tester.pumpAndSettle();
    expect(find.textContaining('diecast/profiles/chat/'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('confirm-remove')));
    await tester.pumpAndSettle();
    expect(store.apps(), isEmpty);
    expect(Directory(store.profile(app.id)).existsSync(), isTrue);

    store.add(name: 'Two', url: normaliseUrl('two.example.com'), shared: true);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Turn a website into an app'), findsOneWidget);
  });
}
