// The window against a pretend `mould`.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mould/core.dart';
import 'package:mould/main.dart';

import 'theme.dart';

class Fake implements Core {
  final calls = <String>[];
  final installs = <String>[];
  String? saved;
  String? active;

  /// The step Anvil refuses, as when its plan is no longer the one shown.
  String? changed;

  Map<String, dynamic> mould(String id, {bool builtin = true}) => {
        'id': id, 'name': 'Mould $id', 'icon': 'code', 'description': 'About $id', 'builtin': builtin, 'imported': false,
        'packages': ['gimp'], 'anvil': <String>[], 'apps': ['org.forgeos.smithy'], 'focus': null, 'features': <String>[],
        'theme': {'dark': true, 'accent': null}, 'forge': {'dock': {'autohide': true}}, 'shortcuts': <String, String>{}, 'command': <dynamic>[],
      };

  @override
  Future<dynamic> run(List<String> args, {String? input}) async {
    calls.add(args.join(' '));
    switch (args.first) {
      case 'list':
        return {'moulds': [mould('dev'), mould('mine', builtin: false)], 'errors': <String>[], 'active': active, 'icons': <String>[],
          'features': {'tiling': {'name': 'Tiled windows', 'description': 'd'}}};
      case 'plan':
        return {'leaves': null, 'imported': true, 'changes': [{'key': 'dock.autohide', 'from': false, 'to': true}], 'focus': null,
          'notes': <String>[], 'apps': ['org.forgeos.smithy'], 'missing_packages': ['gimp'], 'anvil': ['rust'],
          'consents': [{'key': 'touch a', 'text': 'touch a', 'why': 'why a'}, {'key': 'touch b', 'text': 'touch b', 'why': ''}]};
      case 'apply':
        active = args[1];
        return {'done': <String>[], 'notes': <String>[], 'failed': <String>[]};
      case 'undo':
        active = null;
        return {'done': <String>[], 'notes': ['dock.pinned: your changes to the list are kept'], 'failed': <String>[]};
      case 'inspect':
        return {'name': 'Theirs', 'command': [{'run': 'curl evil', 'why': ''}], 'bundled': {'f': {'name': 'F', 'command': [{'run': 'rm x', 'why': ''}]}}, 'features': ['f']};
      case 'save':
        saved = input;
        return null;
      default:
        return {'id': 'mine'};
    }
  }

  @override
  Future<Map<String, dynamic>> anvilPlan(List<String> args) async {
    calls.add('anvil ${args.join(' ')} --dry-run');
    Map<String, dynamic> item(String name, {bool asked = true, String? foreign}) =>
        {'name': name, 'version': '1-1', 'foreign': foreign, 'installed_size': 1048576, 'download_size': 1048576, 'asked': asked};
    return {
      'install': args.contains('--packages')
          ? [item('gimp'), item('babl', asked: false)]
          : [item('rustup', foreign: 'chaotic-aur'), item('babl', asked: false), item('llvm-libs', asked: false)],
      'unavailable': <String>[], 'partial': false,
    };
  }

  @override
  Future<void> anvil(List<String> args) async {
    if (args.join(' ').startsWith(changed ?? '-')) throw MouldError('The plan has changed.');
    installs.add(args.join(' '));
  }
}

Future<void> start(WidgetTester t, Fake core, {bool dark = true, String? at}) async {
  useTheme(dark: dark);
  t.view.physicalSize = const Size(1100, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MouldApp(core: core, start: at));
  await t.pumpAndSettle();
}

void main() {
  for (final dark in [true, false]) {
    testWidgets('switching shows the changes and runs only ticked commands (${dark ? 'dark' : 'light'})', (t) async {
      final core = Fake();
      await start(t, core, dark: dark);
      await t.tap(find.byKey(const ValueKey('switch')));
      await t.pumpAndSettle();
      expect(find.text('off  →  on'), findsOneWidget);
      expect(core.calls.any((c) => c.startsWith('apply')), isFalse);
      await t.ensureVisible(find.byKey(const ValueKey('consent-touch b')));
      await t.tap(find.byKey(const ValueKey('consent-touch b')));
      await t.pumpAndSettle();
      await t.tap(find.text('Switch'));
      await t.pumpAndSettle();
      expect(core.calls, contains('apply dev --allow-command touch b'));
      expect(core.installs, isEmpty, reason: 'installing is off until ticked');
      await t.tap(find.byKey(const ValueKey('undo')));
      await t.pumpAndSettle();
      expect(find.textContaining('your changes to the list are kept'), findsOneWidget);
    });
  }

  Future<void> askToInstall(WidgetTester t, Fake core) async {
    await start(t, core);
    await t.tap(find.byKey(const ValueKey('switch')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Install what it needs with Anvil'));
    await t.tap(find.text('Install what it needs with Anvil'));
    await t.pumpAndSettle();
    await t.tap(find.text('Switch'));
    await t.pumpAndSettle();
  }

  testWidgets('all that would be installed is shown first, and only that goes in', (t) async {
    final core = Fake();
    await askToInstall(t, core);
    for (final name in ['gimp', 'babl', 'llvm-libs', 'rustup']) {
      expect(find.descendant(of: find.byType(Dialog), matching: find.text(name)), findsOneWidget, reason: name);
    }
    expect(find.textContaining('rustup (chaotic-aur)'), findsOneWidget);
    expect(find.textContaining('4 MiB to download'), findsOneWidget);
    expect(core.installs, isEmpty);
    expect(core.calls.any((c) => c.startsWith('apply')), isFalse);
    await t.tap(find.text('Install and switch'));
    await t.pumpAndSettle();
    expect(core.installs, ['add --packages gimp --expect gimp=1-1,babl=1-1', 'add rust --expect rustup=1-1,llvm-libs=1-1']);
    expect(core.calls, contains('apply dev'));
  });

  testWidgets('saying no to the list installs and switches nothing', (t) async {
    final core = Fake();
    await askToInstall(t, core);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(core.installs, isEmpty);
    expect(core.calls.any((c) => c.startsWith('apply')), isFalse);
  });

  testWidgets('a plan that has changed stops the installing', (t) async {
    final core = Fake()..changed = 'add --packages';
    await askToInstall(t, core);
    await t.tap(find.text('Install and switch'));
    await t.pumpAndSettle();
    expect(core.installs, isEmpty, reason: 'nothing after the step that was refused');
    expect(find.textContaining('The plan has changed.'), findsOneWidget);
  });

  testWidgets('an import is shown in full, its features too', (t) async {
    final core = Fake();
    await start(t, core);
    await t.tap(find.text('Import'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '/x.mould');
    await t.tap(find.text('Look inside'));
    await t.pumpAndSettle();
    expect(find.text('curl evil'), findsOneWidget);
    expect(find.text('rm x'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(core.calls.any((c) => c.startsWith('import')), isFalse);
  });

  testWidgets('editing saves the mould without any toml', (t) async {
    final core = Fake();
    await start(t, core, at: 'edit:mine');
    await t.enterText(find.byType(TextField).first, 'Renamed');
    await t.tap(find.byKey(const ValueKey('save')));
    await t.pumpAndSettle();
    final m = jsonDecode(core.saved!) as Map<String, dynamic>;
    expect(m['name'], 'Renamed');
    expect(m['forge'], {'dock': {'autohide': true}});
    expect(m['theme'], {'dark': true});
    expect(m.containsKey('focus'), isFalse);
    expect(core.calls, contains('save mine'));
  });
}
