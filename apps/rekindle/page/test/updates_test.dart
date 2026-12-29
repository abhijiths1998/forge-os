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
  'updating': status('updating', {'available': available(), 'run': true, 'percent': 83, 'message': 'Checking the files'}),
  'fetching': status('updating', {'available': available(), 'run': true, 'percent': 40, 'message': 'Downloading: 340 MB of 640 MB'}),
  'building': status('updating', {'available': available(), 'run': true, 'percent': 24, 'message': 'Trying the graphics driver with the new kernel', 'step': 3, 'steps': 8, 'long': true, 'elapsed': 260}),
  'quiet': status('updating', {'available': available(), 'run': true, 'percent': 47, 'message': 'Trying the graphics driver with the new kernel', 'step': 3, 'steps': 8, 'long': true, 'elapsed': 730, 'quiet_since': at(DateTime(2026, 12, 28, 20, 9))}),
  'paused': status('paused', {'available': available(), 'run': true, 'percent': 40}),
  'consent': status('consent', {'available': available(), 'run': true, 'message': 'There is no way back from this update.'}),
  'countdown': status('countdown',
      {'available': available(), 'run': true, 'percent': 100, 'seconds': 42, 'message': 'Restarting to finish the update. Save your work'}),
  'held': status('waiting-restart', {'available': available(), 'run': true, 'percent': 100, 'message': 'Smelter is keeping the computer on.'}),
  'later': status('needs-restart', {'available': available(), 'run': true, 'tonight': false}),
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

Widget app(Fake fake, String look) {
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
            children: [UpdatesPage(palette: p, run: fake.run, now: () => now)],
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

  testWidgets('one press updates, with no second question', (tester) async {
    screen(tester);
    for (final state in ['found', 'down', 'ready']) {
      final fake = Fake(states[state]!)..replies['update'] = states['updating']!;
      await tester.pumpWidget(app(fake, 'dark'));
      await tester.pump();
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(fake.asked, ['update'], reason: state);
      expect(find.text('Updating to Forge 2.1'), findsOneWidget);
      expect(find.textContaining('Checking the files. 83 %'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('each step of a run offers its own answers', (tester) async {
    screen(tester);
    final offers = {
      'updating': {'Cancel': 'cancel'},
      'fetching': {'Pause': 'pause', 'Cancel': 'cancel'},
      'paused': {'Go on': 'resume', 'Cancel': 'cancel'},
      'consent': {'Update all the same': 'without-undo', 'Cancel': 'cancel'},
      'countdown': {'Restart now': 'restart', 'Later': 'later'},
      'held': {'Restart now': 'restart', 'Later': 'later'},
      'later': {'Restart now': 'restart', 'Install when I shut down': 'tonight', 'Not after all': 'cancel'},
      'tonight': {'Restart now': 'restart', 'Not after all': 'cancel'},
    };
    for (final entry in offers.entries) {
      for (final button in entry.value.entries) {
        final fake = Fake(states[entry.key]!);
        await tester.pumpWidget(app(fake, 'dark'));
        await tester.pump();
        await tester.tap(find.text(button.key));
        await tester.pump(const Duration(milliseconds: 100));
        expect(fake.asked, [button.value], reason: entry.key);
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('the countdown is followed second by second, and drivers have no number', (tester) async {
    screen(tester);
    final fake = Fake(states['countdown']!);
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    expect(find.text('Restarting in 42 seconds'), findsOneWidget);
    fake.answer = {...states['countdown']!, 'seconds': 41};
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Restarting in 41 seconds'), findsOneWidget);
    fake.answer = {...states['updating']!, 'percent': null, 'message': 'This can take several minutes'};
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.textContaining('several minutes'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('progress says the step, how long, and when it is quiet', (tester) async {
    screen(tester);
    Future<void> show(String state) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(Fake(states[state]!), 'dark'));
      await tester.pump();
    }

    double? bar() => tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value;
    const several = 'This can take several minutes. Keep the computer plugged in.';

    // An older rekindle says only how far: no step, no empty line.
    await show('updating');
    expect(bar(), 0.83);
    expect(find.textContaining('Step '), findsNothing);
    expect(find.text(several), findsNothing);

    await show('building');
    expect(bar(), 0.24);
    expect(find.textContaining('Trying the graphics driver with the new kernel. 24 %'), findsOneWidget);
    expect(find.text('Step 3 of 8, 4 min so far'), findsOneWidget);
    expect(find.text(several), findsOneWidget);
    expect(find.textContaining('Still working'), findsNothing);
    final semantics = tester.ensureSemantics();
    final spoken = tester.getSemantics(find.byType(LinearProgressIndicator));
    expect((spoken.label, spoken.value), ('Progress', '24 %'));
    semantics.dispose();

    await show('quiet');
    expect(bar(), 0.47);
    expect(find.text('Still working. Nothing has moved since 20:09. Keep the computer plugged in.'), findsOneWidget);

    await show('failed');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('Still working'), findsNothing);
    expect(find.text('There is not enough room on the disk.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with motion turned off nothing slides', (tester) async {
    screen(tester);
    final fake = Fake({...states['updating']!, 'percent': null});
    await tester.pumpWidget(Builder(
        builder: (c) => MediaQuery(
            data: MediaQueryData.fromView(View.of(c)).copyWith(disableAnimations: true), child: app(fake, 'dark'))));
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('why the last run stopped is said', (tester) async {
    screen(tester);
    await tester.pumpWidget(app(Fake({...states['found']!, 'note': 'The password was not given.'}), 'dark'));
    await tester.pump();
    expect(find.text('The password was not given.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('apps update in one press, with no restart, and are named', (tester) async {
    screen(tester);
    final done = {...updated, 'without_restart': true, 'installed': '2.1'};
    final fake = Fake(states['small']!)..replies['update'] = done;
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    expect(find.text('2 apps have updates'), findsOneWidget);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(fake.asked, ['update']);
    expect(find.textContaining('Etch and Cinder were updated just now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // What the real client said going from version A to B (tests/update.rs writes
  // the file): the page names the one app and its size, and says when it is in.
  testWidgets('the page reports the one changed app', (tester) async {
    screen(tester);
    final said = (jsonDecode(File('test/two_versions.json').readAsStringSync()) as Map<String, dynamic>)
        .map((k, v) => MapEntry(k, v as Map<String, dynamic>));
    final fake = Fake(said['check']!)..replies['update'] = said['apply']!;
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    expect(find.text('1 app has an update'), findsOneWidget);
    expect(find.text('Etch. No restart needed.'), findsOneWidget);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(fake.asked, ['update']);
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

  testWidgets('going back says what goes', (tester) async {
    screen(tester);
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
