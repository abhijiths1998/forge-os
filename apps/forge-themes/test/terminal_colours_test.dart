// The Terminal colours section: Meniscus's theme in its state file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_themes/fetch.dart';
import 'package:forge_ui/forge_ui.dart';

void main() {
  late Directory dir;
  late File state;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('terminal-colours');
    state = File('${dir.path}/forge/meniscus.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void put(String text) {
    state.parent.createSync(recursive: true);
    state.writeAsStringSync(text);
  }

  Future<void> show(WidgetTester tester) async {
    final palette = ForgePalette.of(forgeGlass);
    await tester.pumpWidget(MaterialApp(
      theme: palette.materialTheme(),
      home: Scaffold(body: FetchPage(palette: palette, stateFile: state)),
    ));
    // The page also asks forge-fetch (two processes): let that finish.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  String? chosen(WidgetTester tester) {
    for (final n in [...meniscusThemes.keys, 'forge']) {
      final s = tester.widget<Semantics>(find
          .ancestor(of: find.byKey(ValueKey('terminal-theme-$n')), matching: find.byType(Semantics))
          .first);
      if (s.properties.selected == true) return n;
    }
    return null;
  }

  Map<String, dynamic> saved() => jsonDecode(state.readAsStringSync()) as Map<String, dynamic>;

  testWidgets('six themes, labelled, with or without forge-fetch', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester);
    expect(find.text('Terminal colours'), findsOneWidget);
    for (final n in ['reef', 'ember', 'glacier', 'kelp', 'ink', 'forge']) {
      expect(find.text(n), findsOneWidget);
      expect(find.bySemanticsLabel('$n terminal colours'), findsOneWidget);
    }
    expect(find.textContaining('Follows your accent colour'), findsOneWidget);
    expect(chosen(tester), 'reef');
    semantics.dispose();
  });

  testWidgets('reads the saved theme', (tester) async {
    put('{"theme":"kelp","logo":"knot"}\n');
    await show(tester);
    expect(chosen(tester), 'kelp');
  });

  testWidgets('choosing writes it, keeping the logo and unknown keys', (tester) async {
    put('{"theme":"kelp","logo":"knot","later":[1,2]}\n');
    await show(tester);
    await tester.tap(find.text('glacier'));
    await tester.pump();
    expect(saved(), {'theme': 'glacier', 'logo': 'knot', 'later': [1, 2]});
    expect(chosen(tester), 'glacier');
    expect(state.parent.listSync().length, 1, reason: 'no temporary file left');
  });

  for (final broken in ['', 'not json', '[1]', '{"theme":7}', '{"theme":"neon"}']) {
    testWidgets('a broken file "$broken" is reef, and can be written', (tester) async {
      put(broken);
      await show(tester);
      expect(chosen(tester), 'reef');
      await tester.tap(find.text('ink'));
      await tester.pump();
      expect(saved()['theme'], 'ink');
    });
  }

  testWidgets('keyboard alone can choose', (tester) async {
    await show(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(saved()['theme'], 'ember');
  });

  testWidgets('a change from outside shows', (tester) async {
    put('{"theme":"reef"}\n');
    await show(tester);
    await tester.runAsync(() async {
      // As Meniscus does it: a temporary file renamed over.
      final tmp = File('${state.path}.new')..writeAsStringSync('{"theme":"ember","logo":"gem"}\n');
      tmp.renameSync(state.path);
    });
    for (var i = 0; i < 20 && chosen(tester) != 'ember'; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
    }
    expect(chosen(tester), 'ember');
  });

  testWidgets('a narrow window wraps without overflow', (tester) async {
    tester.view.physicalSize = const Size(300, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final palette = ForgePalette.of(forgeGlass);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: TerminalColours(palette: palette, stateFile: state)))));
    expect(tester.takeException(), isNull);
    expect(tester.getTopLeft(find.text('forge')).dy, greaterThan(tester.getTopLeft(find.text('reef')).dy));
  });

  test('the colours are Meniscus\'s', () {
    final c = File('../meniscus/src/meniscus-gl.c').readAsStringSync();
    for (final e in meniscusThemes.entries) {
      final hex = e.value.map((c) => '"#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}"').join(', ');
      expect(c, contains(RegExp('"${e.key}",\\s+\\{ ${RegExp.escape(hex)} \\}')));
    }
  });
}
