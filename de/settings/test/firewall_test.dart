// The Firewall page, from a stand-in `forge-firewall`; with PICTURES=1 also
// pictures of it in test/pictures (dark and light).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:temper/firewall.dart';

/// Keeps the switches as the real one would.
class Fake {
  Fake({this.enabled = true, this.other = '', this.code = 0});
  bool enabled;
  final String other;
  final int code;
  final allowed = <String>{};
  final asked = <String>[];

  Future<(int, String)> run(List<String> args) async {
    if (args.first == 'status') {
      return (
        0,
        jsonEncode({
          'enabled': enabled,
          'phones': allowed.contains('phones'),
          'steam': allowed.contains('steam'),
          'ssh': allowed.contains('ssh'),
          'other': other,
        })
      );
    }
    asked.add(args.join(' '));
    if (code != 0) return (code, 'forge-firewall: the rules could not be loaded; nothing was changed');
    switch (args.first) {
      case 'on' || 'off':
        enabled = args.first == 'on';
      case 'allow':
        allowed.add(args[1]);
      case 'deny':
        allowed.remove(args[1]);
    }
    return (0, '');
  }
}

final key = GlobalKey();

Widget app(Firewall run, {bool dark = true}) {
  final p = ForgePalette.of(dark ? forgeGlass : ForgeTheme.fromJson({...forgeGlass.toJson(), 'dark': false}));
  return RepaintBoundary(
    key: key,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: p.materialTheme(),
      home: Scaffold(
        body: ColoredBox(
          color: p.surface,
          child: ListView(padding: const EdgeInsets.all(26), children: [FirewallPage(palette: p, run: run)]),
        ),
      ),
    ),
  );
}

Future<void> picture(WidgetTester tester, String name) async {
  if (Platform.environment['PICTURES'] == null) return;
  await tester.runAsync(() async {
    final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('test/pictures/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    Future<void> load(String family, String file) async {
      if (!File(file).existsSync()) return;
      await (FontLoader(family)..addFont(File(file).readAsBytes().then(ByteData.sublistView))).load();
    }

    await load('Plus Jakarta Sans', Process.runSync('fc-match', ['-f', '%{file}', 'Plus Jakarta Sans']).stdout as String);
    final flutter = File(Process.runSync('which', ['flutter']).stdout.toString().trim()).resolveSymbolicLinksSync();
    await load('MaterialIcons', '${File(flutter).parent.path}/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  });

  Future<void> show(WidgetTester tester, Fake fake, {bool dark = true}) async {
    tester.view.physicalSize = const Size(820, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(fake.run, dark: dark));
    await tester.pumpAndSettle();
  }

  Finder switchOf(String title) =>
      find.descendant(of: find.ancestor(of: find.text(title), matching: find.byType(Row)).first, matching: find.byType(Switch));

  testWidgets('the few allowed things are switches, and so is the whole', (tester) async {
    final fake = Fake();
    await show(tester, fake);
    expect(find.text('The firewall is on'), findsOneWidget);
    await tester.tap(switchOf('Phones'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(switchOf('Phones')).value, isTrue);
    await tester.tap(switchOf('Phones'));
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(fake.asked, ['allow phones', 'deny phones', 'off']);
    expect(find.text('The firewall is off'), findsOneWidget);
    expect(find.text('Let in'), findsNothing);
  });

  testWidgets('it works by keyboard', (tester) async {
    final fake = Fake();
    await show(tester, fake);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(fake.asked, ['off']);
  });

  testWidgets('a password not given changes nothing, and says so', (tester) async {
    final fake = Fake(code: 126);
    await show(tester, fake);
    await tester.tap(switchOf('Remote login'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing was changed: the password was not given.'), findsOneWidget);
    expect(tester.widget<Switch>(switchOf('Remote login')).value, isFalse);
  });

  testWidgets('another firewall is said, and not installed too', (tester) async {
    await show(tester, Fake(enabled: false, other: 'ufw'));
    expect(find.text('Another firewall is in charge'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app((args) async => (127, '')));
    await tester.pumpAndSettle();
    expect(find.text('The firewall is not set up here'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
  });

  for (final dark in [true, false]) {
    testWidgets('pictures, ${dark ? 'dark' : 'light'}', (tester) async {
      final fake = Fake()..allowed.add('phones');
      await show(tester, fake, dark: dark);
      await picture(tester, '${dark ? 'dark' : 'light'}-firewall');
    });
  }
}
