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
      'settings': {'look': 'daily', 'download': true, 'early': false, 'security': true},
      ...more,
    };

Map<String, dynamic> available({bool restart = true}) => {
      'version': '2.1',
      'forge': true,
      'restart': restart,
      'download_bytes': restart ? 640000000 : 38000000,
      'forge_bytes': restart ? 277000000 : 38000000,
      'system_bytes': restart ? 363000000 : 0,
      'largest': restart
          ? [
              {'name': 'linux', 'bytes': 148000000, 'here': false},
              {'name': 'linux-firmware-nvidia', 'bytes': 104000000, 'here': false},
              {'name': 'mesa', 'bytes': 42000000, 'here': true},
              {'name': 'llvm-libs', 'bytes': 41000000, 'here': false},
              {'name': 'a-package-with-a-remarkably-long-name-that-goes-on-and-on-and-on-git', 'bytes': 21000000, 'here': false},
            ]
          : [],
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

const unsafe = {
  'on': true,
  'items': [
    {'package': 'linux', 'severity': 'critical', 'what': 'An attacker could run programs on this computer.'},
    {'package': 'mesa', 'severity': 'high', 'what': 'Something could make it crash or hang.'},
    {'package': 'curl', 'severity': 'unknown', 'what': 'It fixes a security problem.'},
  ],
};

final states = <String, Map<String, dynamic>>{
  'security': status('available', {'available': available(), 'security': unsafe}),
  'ok': status('up-to-date'),
  'clean': status('up-to-date', {'choices': cleanup(false)}),
  'chosen': status('available', {'available': available(), 'choices': cleanup(true)}),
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

/// The clean-up offered, chosen or not.
Map<String, dynamic> cleanup(bool chosen) => {
      'kernel': {'chosen': chosen},
      'remove': {
        'chosen': chosen,
        'packages': [
          {'name': 'cuda', 'bytes': 4600000000},
          {'name': 'ollama-cuda', 'bytes': 1900000000},
          {'name': 'linux-zen', 'bytes': 250000000},
          {'name': 'linux-zen-headers', 'bytes': 180000000},
          {'name': 'cccl', 'bytes': 17000000},
        ],
      },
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

/// The screen as it is now, into test/pictures, when asked for.
Future<void> picture(WidgetTester tester, GlobalKey key, String name) async {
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
        await picture(tester, key, '$look-${entry.key}');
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

  testWidgets('what is coming is said in two parts, with the largest on asking', (tester) async {
    screen(tester);
    final fake = Fake(states['found']!);
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    for (final text in ['Forge, 3 packages', '277 MB', 'System (Arch), 28 packages', '363 MB', 'Total to download', '640 MB']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.text('Linux kernel'), findsNothing);
    await tester.tap(find.text('Largest'));
    await tester.pump();
    expect(find.text('Linux kernel'), findsOneWidget);
    expect(find.text('148 MB'), findsOneWidget);
    expect(find.text('Hardware firmware for Nvidia'), findsOneWidget);
    expect(find.text('42 MB, downloaded'), findsOneWidget);
    // One button for all of it.
    expect(find.text('Update'), findsOneWidget);
    expect(fake.asked, isEmpty);
    await tester.tap(find.text('Hide largest'));
    await tester.pump();
    expect(find.text('Linux kernel'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await tester.pumpWidget(app(Fake(states['ready']!), 'dark'));
    await tester.pump();
    expect(find.text('downloaded'), findsNWidgets(2));
    expect(find.text('Total to download'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    // An older rekindle: the total in the sentence, as before.
    final old = {...available()}..remove('forge_bytes')..remove('system_bytes');
    await tester.pumpWidget(app(Fake(status('available', {'available': old})), 'dark'));
    await tester.pump();
    expect(find.textContaining('640 MB to download'), findsOneWidget);
    expect(find.text('Total to download'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pictures of the fold-out, and of the choice made', (tester) async {
    screen(tester);
    for (final look in ['dark', 'light']) {
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(key: key, child: app(Fake(states['found']!), look)));
      await tester.pump();
      await tester.tap(find.text('Largest'));
      await tester.pump(const Duration(milliseconds: 300));
      await picture(tester, key, '$look-largest');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(RepaintBoundary(key: key, child: app(Fake(states['chosen']!), look)));
      await tester.pump();
      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pump(const Duration(milliseconds: 500));
      await picture(tester, key, '$look-chosen');
      await tester.pumpWidget(const SizedBox());
    }
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: app(Fake(states['chosen']!), 'dark')));
    await tester.pump();
    await tester.tap(find.text('Largest'));
    await tester.pump(const Duration(milliseconds: 300));
    await picture(tester, key, 'dark-large-text');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a clean-up is off until chosen, says when, and can be taken back', (tester) async {
    screen(tester);
    final fake = Fake(states['clean']!)
      ..replies['choose kernel on'] = states['chosen']!
      ..replies['choose kernel off'] = states['clean']!;
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pump();
    final switches = find.byWidgetPredicate((w) => w is Switch);
    bool on(int i) => tester.widget<Switch>(switches.at(i)).value;
    // Look, then the three settings toggles, then the two choices.
    expect((on(3), on(4)), (false, false));
    expect(find.textContaining('NVIDIA CUDA toolkit (4.6 GB)'), findsOneWidget);
    expect(find.textContaining('with the next update'), findsNothing);
    await tester.ensureVisible(switches.at(3));
    await tester.tap(switches.at(3));
    await tester.pumpAndSettle();
    expect(on(3), true);
    expect(find.textContaining('Chosen: it happens with the next update.'), findsNWidgets(2));
    // The offer above it is new, and pushes it down.
    await tester.ensureVisible(switches.at(3));
    await tester.pumpAndSettle();
    await tester.tap(switches.at(3));
    await tester.pumpAndSettle();
    expect(on(3), false);
    expect(fake.asked, ['choose kernel on', 'choose kernel off']);
    // A screen reader hears which switch is which.
    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp('^Remove what isn’t needed')), findsWidgets);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('large text and long names stay on the screen', (tester) async {
    screen(tester);
    final long = 'a-package-with-a-remarkably-long-name-that-goes-on-and-on-and-on-git';
    for (final state in ['found', 'ready', 'down', 'small', 'clean', 'chosen', 'waiting']) {
      for (final width in [1000.0, 560.0]) {
        tester.view.physicalSize = Size(width, 760);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(app(Fake({...states[state]!, 'held': [long]}), 'dark'));
        await tester.pump();
        if (find.text('Largest').evaluate().isNotEmpty) {
          await tester.ensureVisible(find.text('Largest'));
          await tester.tap(find.text('Largest'));
          await tester.pump();
        }
        // The rows further down are built as they come into view.
        for (var i = 0; i < 8; i++) {
          await tester.drag(find.byType(ListView), const Offset(0, -500));
          await tester.pump();
        }
        expect(tester.takeException(), isNull, reason: '$state at $width');
        await tester.pumpWidget(const SizedBox());
      }
    }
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

  testWidgets('security fixes are listed, and the check can be switched off', (tester) async {
    final fake = Fake(states['security']!);
    screen(tester);
    await tester.pumpWidget(app(fake, 'dark'));
    await tester.pumpAndSettle();
    expect(find.text('Security fixes waiting'), findsOneWidget);
    expect(find.text('Linux kernel'), findsWidgets);
    expect(find.text('Critical'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Security check'), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.ancestor(of: find.text('Security check'), matching: find.byType(Row)).first, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(fake.asked, ['settings security off']);
  });
}
