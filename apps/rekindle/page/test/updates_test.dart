// Every state of the page, from a stand-in `rekindle`; with PICTURES=1 also a
// picture of each in test/pictures (dark, light and another accent).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:rekindle_page/updates.dart';

final now = DateTime(2026, 12, 28, 20, 14);
int at(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

Map<String, dynamic> status(String state, [Map<String, dynamic> more = const {}]) => {
      'state': state,
      'message': '',
      'installed': '2.0',
      'available': null,
      'checked': at(DateTime(2026, 12, 28, 9, 12)),
      'held': [],
      'new_config_files': [],
      'can_go_back': false,
      'settings': {'look': 'daily', 'download': true, 'early': false},
      ...more,
    };

Map<String, dynamic> available({bool restart = true}) => {
      'version': '2.1',
      'forge': true,
      'restart': restart,
      'download_bytes': restart ? 640000000 : 38000000,
      'forge_packages': restart ? ['hearth', 'etch', 'prospector'] : ['etch', 'cinder'],
      'system_packages': restart ? 28 : 0,
      'kernel': restart ? '7.0.2' : null,
      'notes': [
        {'title': 'Focus from the panel', 'text': 'Start a quiet hour with one click on the clock.'},
        {'title': 'Less memory', 'text': 'The desktop gives back what it no longer needs.'},
        {'title': 'Security fixes', 'text': 'Prospector and 28 system packages.'},
      ],
    };

final updated = status('updated', {
  'installed': '2.1',
  'updated_at': at(DateTime(2026, 12, 28, 20, 10)),
  'can_go_back': true,
  'back_version': '2.0',
  'back_until': at(DateTime(2027, 1, 11)),
});

final states = <String, Map<String, dynamic>>{
  'ok': status('up-to-date'),
  'found': status('available', {'available': available()}),
  'small': status('available', {'available': available(restart: false)}),
  'down': status('downloading', {'available': available(), 'downloaded_bytes': 294000000}),
  'ready': status('ready', {'available': available()}),
  'tonight': status('needs-restart', {'available': available(), 'tonight': true}),
  'updated': updated,
  'undone': status('went-back', {'message': 'Version 2.1 did not start properly, so Forge went back by itself.', 'available': available()}),
  'offline': status('offline'),
  'refused': status('refused', {'message': 'It did not carry the Forge signature, so it was deleted.'}),
  'waiting': status('waiting', {'message': 'Some updates need a newer Forge first. They install together with it.', 'held': ['nvidia-utils']}),
  'failed': status('failed', {'message': 'There is not enough room on the disk.'}),
};

/// A rekindle that answers with [now_] and records what it was asked.
class Fake {
  Fake(this.answer);
  Map<String, dynamic> answer;
  final asked = <String>[];
  final replies = <String, Map<String, dynamic>>{};

  Future<Map<String, dynamic>> run(List<String> args, {void Function(String)? step}) async {
    final what = args.join(' ');
    if (what != 'status') asked.add(what);
    return answer = replies[what] ?? answer;
  }
}

ForgeTheme theme(String look) => switch (look) {
      'light' => ForgeTheme.fromJson({...forgeGlass.toJson(), 'dark': false}),
      'peach' => ForgeTheme.fromJson({...forgeGlass.toJson(), 'accent': '#f4b08f'}),
      _ => forgeGlass,
    };

Widget app(Fake fake, String look, {Future<void> Function()? restart}) {
  final p = ForgePalette.of(theme(look));
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: p.materialTheme(),
    home: Scaffold(
      // A picture needs a wallpaper behind the glass; this stands in for one.
      body: DecoratedBox(
        decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF6B7FB8), Color(0xFFD99A8B)])),
        child: ColoredBox(
          color: p.window,
          child: ListView(
            padding: const EdgeInsets.all(26),
            children: [UpdatesPage(palette: p, run: fake.run, now: () => now, restart: restart)],
          ),
        ),
      ),
    ),
  );
}

Future<void> fonts() async {
  Future<void> load(String family, String file) async {
    if (!File(file).existsSync()) return;
    await (FontLoader(family)..addFont(File(file).readAsBytes().then(ByteData.sublistView))).load();
  }

  final jakarta = Process.runSync('fc-match', ['-f', '%{file}', 'Plus Jakarta Sans']).stdout as String;
  await load('Plus Jakarta Sans', jakarta);
  final flutter = File(Process.runSync('which', ['flutter']).stdout.toString().trim()).resolveSymbolicLinksSync();
  await load('MaterialIcons', '${File(flutter).parent.path}/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  setUpAll(fonts);

  void screen(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  for (final look in ['dark', 'light', 'peach']) {
    testWidgets('every state, $look', (tester) async {
      screen(tester);
      for (final entry in states.entries) {
        final key = GlobalKey();
        await tester.pumpWidget(RepaintBoundary(key: key, child: app(Fake(entry.value), look)));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull, reason: entry.key);
        if (Platform.environment['PICTURES'] != null) {
          await tester.runAsync(() async {
            final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            File('test/pictures/$look-${entry.key}.png')
              ..createSync(recursive: true)
              ..writeAsBytesSync(data!.buffer.asUint8List());
          });
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('restarting asks first; tonight does not', (tester) async {
    screen(tester);
    final fake = Fake(states['ready']!)..replies['apply --tonight'] = states['tonight']!;
    var restarted = 0;
    await tester.pumpWidget(app(fake, 'dark', restart: () async => restarted++));
    await tester.pump();
    await tester.tap(find.text('Restart and update'));
    await tester.pumpAndSettle();
    expect(find.text('Restart and update now?'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(fake.asked, isEmpty);
    await tester.tap(find.text('Tonight at shutdown'));
    await tester.pumpAndSettle();
    expect(fake.asked, ['apply --tonight']);
    await tester.tap(find.text('Restart now'));
    expect(restarted, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('apps update in one press, with no restart, and are named', (tester) async {
    screen(tester);
    final ready = status('ready', {'available': available(restart: false)});
    final done = {...updated, 'without_restart': true, 'installed': '2.1'};
    final fake = Fake(states['small']!)
      ..replies['download'] = ready
      ..replies['apply'] = done;
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    expect(find.text('2 apps have updates'), findsOneWidget);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(fake.asked, ['download', 'apply']);
    expect(find.textContaining('Etch and Cinder were updated just now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // What the real client said going from version A to B (tests/update.rs writes
  // the file): the page names the one app and its size, and says when it is in.
  testWidgets('the page reports the one changed app', (tester) async {
    screen(tester);
    final said = (jsonDecode(File('test/two_versions.json').readAsStringSync()) as Map<String, dynamic>)
        .map((k, v) => MapEntry(k, v as Map<String, dynamic>));
    final fake = Fake(said['check']!)
      ..replies['download'] = said['download']!
      ..replies['apply'] = said['apply']!;
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    expect(find.text('1 app has an update'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Etch, \d+ MB in all\. No restart needed\.')), findsOneWidget);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(fake.asked, ['download', 'apply']);
    expect(find.textContaining('Etch was updated just now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after going back it says where the newer files are', (tester) async {
    screen(tester);
    final fake = Fake({
      ...states['undone']!,
      'kept': {'name': '@rekindle-broken-7', 'device': '/dev/sda2', 'until': at(DateTime(2027, 1, 11))},
    });
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    expect(find.textContaining('sudo mount -o subvol=@rekindle-broken-7 /dev/sda2 /mnt'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('says why the system part is left for later', (tester) async {
    screen(tester);
    final why = 'Etch still needs libepoxy.so.0; the system part waits for a new Etch.';
    await tester.pumpWidget(app(Fake({...states['small']!, 'system_waits': why}), 'dark'));
    await tester.pump();
    expect(find.text(why), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a system with no way back is asked about; going back says what goes', (tester) async {
    screen(tester);
    final fake = Fake(states['ready']!)
      ..replies['apply --tonight'] = {...states['ready']!, 'needs_no_undo_consent': true, 'error': 'No way back.'}
      ..replies['apply --tonight --without-undo'] = states['tonight']!;
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    await tester.tap(find.text('Tonight at shutdown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update all the same'));
    await tester.pumpAndSettle();
    expect(fake.asked, ['apply --tonight', 'apply --tonight --without-undo']);
    await tester.pumpWidget(const SizedBox());

    final back = Fake(updated);
    await tester.pumpWidget(app(back, 'dark'));
    await tester.pump();
    await tester.tap(find.text('Go back to 2.0'));
    await tester.pumpAndSettle();
    expect(find.textContaining('a new password, a new user, a printer'), findsOneWidget);
    // The dialog says what goes, not only what stays.
    expect(find.textContaining('what programs keep in /var'), findsOneWidget);
    await tester.tap(find.text('Restart and go back'));
    await tester.pumpAndSettle();
    expect(back.asked, ['back']);
    await tester.pumpWidget(const SizedBox());
  });
}
