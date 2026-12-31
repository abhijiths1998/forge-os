// The window's pages and keys, with made-up results.
import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/inspect.dart';
import 'package:smelter/core/install.dart';
import 'package:smelter/ui/app.dart';
import 'package:smelter/ui/controller.dart';

import 'fixtures.dart' show png;

void main() {
  Info debInfo() => Info('/x/hello.deb', Format.deb, 1000)
    ..name = 'Hello'
    ..package = 'hello'
    ..id = 'deb-hello'
    ..steps = ['Unpack it.']
    ..choices = [Choice('install', 'Unpack this file anyway')]
    ..alternatives = [Alternative('repo', 'hello', version: '2.0-1')];

  Future<Controller> open(WidgetTester tester, Info Function() info) async {
    final c = Controller(Env({'HOME': '/nonexistent', 'PATH': ''}),
        inspector: (_, _) async => info(), fetch: (_) async => '{"results":[]}');
    await tester.pumpWidget(SmelterApp(controller: c, palette: ForgePalette.of(forgeGlass)));
    return c;
  }

  testWidgets('home, a package page with its better source, the AUR only on request, Escape back', (tester) async {
    tester.view.physicalSize = const Size(760, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await open(tester, debInfo);
    expect(find.text('Drop a package here'), findsOneWidget);
    await c.openFile('/x/hello.deb');
    await tester.pumpAndSettle();
    expect(find.text('Better: get it made for this system'), findsOneWidget);
    expect(find.text('Unpack this file anyway'), findsOneWidget);
    expect(find.textContaining('sends the name "hello"'), findsOneWidget);
    expect(c.aur, isNull);
    await tester.tap(find.text('Check the AUR'));
    await tester.pumpAndSettle();
    expect(find.text('The AUR has no package called hello.'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(c.stage, Stage.home);
  });

  testWidgets('a refusal has a reason and no install button', (tester) async {
    final c = await open(tester, () => Info('/x/a.dmg', Format.dmg, 10)
      ..name = 'a'
      ..refusal = 'This is for macOS.');
    await c.openFile('/x/a.dmg');
    await tester.pumpAndSettle();
    expect(find.text('This is for macOS.'), findsOneWidget);
    expect(find.text('Install'), findsNothing);
    expect(find.text('Close'), findsOneWidget);
  });

  testWidgets('a Windows program without Wine offers to install it', (tester) async {
    final c = await open(tester, () => Info('/x/a.exe', Format.exe, 10)
      ..name = 'a'
      ..refusal = 'This Windows program needs Wine, which is not installed.'
      ..needs = 'wine-staging');
    await c.openFile('/x/a.exe');
    await tester.pumpAndSettle();
    expect(find.text('Wine is needed first'), findsOneWidget);
    expect(find.text('Install Wine'), findsOneWidget);
    expect(find.text('Run installer'), findsNothing);
  });

  Future<Controller> sheet(WidgetTester tester, {String format = 'appimage', String problem = ''}) async {
    tester.view.physicalSize = const Size(980, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await open(tester, debInfo);
    c.asking = Manifest(id: 'a', format: format, name: 'Reel', access: '', about: const {
      'from': 'https://reel.example/Reel.AppImage',
      'path': '/x/Reel-3.2.AppImage',
      'size': '88080384',
    });
    c.sheetProblem = problem;
    c.blocked = problem.isNotEmpty;
    c.stage = Stage.sheet;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets('the sheet: contained first, nothing switched on, the facts', (tester) async {
    await sheet(tester);
    expect(find.text('Open Reel for the first time?'), findsOneWidget);
    expect(find.textContaining('from reel.example'), findsOneWidget);
    expect(find.text('Reel-3.2.AppImage'), findsOneWidget);
    expect(find.text('84 MB'), findsOneWidget);
    expect(find.text('Not signed'), findsOneWidget);
    expect(find.text('Open contained'), findsOneWidget);
    expect(tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).map((t) => t.value), [false, false, false]);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('full access warns, needs a password, and keeps none after use', (tester) async {
    final c = await sheet(tester);
    await tester.tap(find.text('Full access'));
    await tester.pumpAndSettle();
    expect(find.text('Reel could do anything you can'), findsOneWidget);
    final button = find.text('Open with full access');
    await tester.tap(button);
    await tester.pump();
    expect(c.deciding, isFalse);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, 'correct horse');
    await tester.pump();
    final controller = tester.widget<TextField>(field).controller!;
    // There is no such install: the attempt fails, as a wrong password would.
    await tester.runAsync(() async {
      await tester.tap(button);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(() => controller.text, returnsNormally);
    expect(controller.text, isEmpty);
    expect(find.textContaining('correct horse'), findsNothing);
    expect(c.sheetProblem, isNotEmpty);
    // Still on full access, with a new and empty field.
    expect(find.text('Open with full access'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller, isNot(same(controller)));
  });

  testWidgets('a package: what it will miss; no broker, no button', (tester) async {
    final c = await sheet(tester, format: 'deb', problem: 'Touchstone is not answering.');
    expect(find.text('Open contained'), findsOneWidget);
    expect(find.text('It may not start, or not fully work'), findsNothing);
    c.asking = Manifest(id: 'd', format: 'deb', name: 'Old', access: '', about: const {'wont': 'etc,multiarch'});
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('It came with files for /etc, which were not installed.'), findsOneWidget);
    expect(find.text('Some of its libraries are in a folder this system does not search.'), findsOneWidget);
    await tester.tap(find.text('Full access'));
    await tester.pumpAndSettle();
    expect(find.text('Touchstone is not answering.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'pw');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(c.deciding, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(c.stage, Stage.home);
  });

  testWidgets('full access for a package asks for the password like an AppImage, and says what will not work',
      (tester) async {
    for (final format in ['appimage', 'deb', 'rpm']) {
      final c = await sheet(tester, format: format);
      await tester.tap(find.text('Full access'));
      await tester.pumpAndSettle();
      expect(find.text('Your password'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
      expect(find.textContaining('camera, microphone and screen'), findsOneWidget);
      expect(find.text('Anything in it that asks for the administrator password will not work.'),
          format == 'appimage' ? findsNothing : findsOneWidget);
      await tester.tap(find.text('Open with full access'));
      await tester.pump();
      expect(c.deciding, isFalse, reason: 'nothing typed yet');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('choosing full access, and a failed try, put the cursor in the password', (tester) async {
    final c = await sheet(tester, format: 'deb');
    bool typing() => tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus;
    await tester.tap(find.text('Full access'));
    await tester.pumpAndSettle();
    expect(typing(), isTrue);
    c.attempt++;
    c.sheetProblem = 'That password is not right.';
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(typing(), isTrue);
  });

  testWidgets('in a narrow window the password field is scrolled into view', (tester) async {
    await sheet(tester, format: 'deb');
    tester.view.physicalSize = const Size(520, 640);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Full access'));
    await tester.tap(find.text('Full access'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
  });

  testWidgets('a removed app\'s box folder is offered apart, and kept unless asked', (tester) async {
    tester.view.physicalSize = const Size(760, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await open(tester, debInfo);
    c.installed = [Manifest(id: 'e', format: 'deb', name: 'Boxed', launch: const ['/x'], boxes: const ['unpacked.e.h0123456789abcdef'])];
    c.stage = Stage.home;
    c.info = null;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('Keep it'));
    await tester.pumpAndSettle();
    expect(find.text('Delete them'), findsNothing);

    c.leftovers.add(Leftover('Boxed', 'unpacked.e.h0123456789abcdef', '/nonexistent/homes/unpacked.e.h0123456789abcdef'));
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Boxed left files in its box'), findsOneWidget);
    expect(find.textContaining('in the home folder of its own'), findsOneWidget);
    await tester.tap(find.text('Keep them'));
    await tester.pumpAndSettle();
    expect(c.leftovers, isEmpty);
  });

  testWidgets('a small icon fills its tile', (tester) async {
    final dir = Directory.systemTemp.createTempSync('icon');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/i.png').writeAsBytesSync(png);
    final c = await sheet(tester);
    c.asking = Manifest(id: 'b', format: 'deb', name: 'Tiny', access: '', icon: '${dir.path}/i.png');
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await tester.pumpAndSettle();
    final icon = tester.widget<Image>(find.byType(Image));
    expect([icon.width, icon.height, icon.fit], [84, 84, BoxFit.contain]);
  });
}
