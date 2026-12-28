// The window against a pretend `anvil`.
import 'package:anvil/core.dart';
import 'package:anvil/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'theme.dart';

class Fake implements Core {
  final calls = <String>[];
  String? fail;

  @override
  Future<dynamic> run(List<String> args) async {
    calls.add(args.join(' '));
    if (fail != null && args.contains('--yes')) throw AnvilError(fail!);
    Map<String, dynamic> part(String id, bool present, {String? aur}) => {
          'id': id, 'name': 'Part $id', 'role': 'Compiler', 'packages': aur == null ? [id] : <String>[], 'present': present,
          'satisfied_by': null, 'aur': aur, 'note': null, 'default': true, 'unavailable': <String>[], 'size': present || aur != null ? 0 : 3 << 20,
        };
    return switch (args.first) {
      'list' => {
          'sets': [
            {'id': 'go', 'name': 'Go', 'summary': 'Go tools', 'parts': [part('go', false), part('git', true), part('x', false, aur: 'x is AUR')], 'wanted': 2, 'present': 1, 'size': 3 << 20, 'added': false},
          ],
          'errors': <String>[],
        },
      'add' when args.contains('--dry-run') => {
          'install': [{'name': 'go', 'version': '1', 'installed_size': 3 << 20, 'asked': true}],
          'present': <String>[], 'unavailable': <String>[], 'installed_size': 3 << 20, 'download_size': 1 << 20, 'partial': false,
        },
      'add' => {'added': ['go']},
      'open' => {'files': ['go.mod'], 'notes': <String>[], 'needs': [
          {'name': 'Go', 'command': 'go', 'package': 'go', 'set': 'go', 'because': 'go.mod', 'wanted': '1.24', 'found': null, 'status': 'missing'},
        ]},
      'doctor' => {'tools': <dynamic>[], 'problems': [{'level': 'error', 'text': 'PATH is wrong'}]},
      _ => <dynamic>[],
    };
  }
}

Future<void> start(WidgetTester t, Fake core, {bool dark = true}) async {
  useTheme(dark: dark);
  t.view.physicalSize = const Size(1100, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(AnvilApp(core: core));
  await t.pumpAndSettle();
}

void main() {
  for (final dark in [true, false]) {
    testWidgets('a set installs only after the list is shown (${dark ? 'dark' : 'light'})', (t) async {
      final core = Fake();
      await start(t, core, dark: dark);
      await t.tap(find.byKey(const ValueKey('set-go')));
      await t.pumpAndSettle();
      expect(find.text('x is AUR'), findsOneWidget);
      expect(find.byKey(const ValueKey('part-x')), findsNothing);
      await t.tap(find.byKey(const ValueKey('install')));
      await t.pumpAndSettle();
      expect(find.text('Install 1 packages?'), findsOneWidget);
      expect(core.calls.any((c) => c.contains('--yes')), isFalse);
      await t.tap(find.text('Install'));
      await t.pumpAndSettle();
      expect(core.calls, contains('add go --parts go --yes'));
      expect(find.text('Installed 1 packages.'), findsOneWidget);
    });
  }

  testWidgets('cancelling installs nothing, and a failure is said', (t) async {
    final core = Fake()..fail = 'Cancelled: no password was given.';
    await start(t, core);
    await t.tap(find.byKey(const ValueKey('set-go')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('install')));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(core.calls.any((c) => c.contains('--yes')), isFalse);
    await t.tap(find.byKey(const ValueKey('install')));
    await t.pumpAndSettle();
    await t.tap(find.text('Install'));
    await t.pumpAndSettle();
    expect(find.text('Cancelled: no password was given.'), findsOneWidget);
  });

  testWidgets('the pages work from the keyboard', (t) async {
    final core = Fake();
    await start(t, core);
    Future<void> ctrl(LogicalKeyboardKey k) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(k);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
    }

    await ctrl(LogicalKeyboardKey.digit4);
    expect(find.text('PATH is wrong'), findsOneWidget);
    await ctrl(LogicalKeyboardKey.digit3);
    await t.enterText(find.byType(TextField), '/tmp/p');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(find.text('Missing'), findsOneWidget);
    expect(core.calls, contains('open /tmp/p'));
  });
}
