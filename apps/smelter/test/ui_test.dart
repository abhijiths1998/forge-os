// The window's pages and keys, with made-up results.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/inspect.dart';
import 'package:smelter/ui/app.dart';
import 'package:smelter/ui/controller.dart';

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
}
