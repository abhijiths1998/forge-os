import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crucible/app.dart';
import 'package:crucible/backend.dart';
import 'package:crucible/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

import 'fake.dart';

const walls = '../../de/session/wallpapers/ForgeStillWater/contents/times';

Future<(Model, FakeBackend)> open(WidgetTester tester, {Size size = const Size(1280, 800), bool dark = true, bool? still}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final backend = FakeBackend();
  final model = Model(backend);
  addTearDown(model.dispose);
  await model.load(poll: false);
  if (Platform.environment['CRUCIBLE_SHOTS'] != null) {
    // Loaded before the first frame: a load begun on the test's own clock
    // can't be waited for.
    await tester.runAsync(() async {
      for (final name in ['night', 'dawn']) {
        final loaded = Completer<void>();
        ResizeImage(FileImage(File('$walls/$name.jpg')), width: 1920)
            .resolve(ImageConfiguration.empty)
            .addListener(ImageStreamListener((_, _) => loaded.isCompleted ? null : loaded.complete(), onError: (e, _) => loaded.completeError(e)));
        await loaded.future;
      }
    });
  }
  await tester.pumpWidget(CrucibleApp(model: model, palette: ForgePalette.of(forgeGlass.copyWith(dark: dark)), wallpapers: walls, still: still));
  await tester.pumpAndSettle();
  return (model, backend);
}

Future<void> fillAccount(Model m, WidgetTester tester) async {
  m.setName('Asha Rao');
  m.edit(() => m.password = m.again = 'stillwater9');
  await tester.pumpAndSettle();
}

Future<void> toCheck(Model m, WidgetTester tester) async {
  await m.next();
  await tester.pumpAndSettle();
  await m.next();
  await tester.pumpAndSettle();
  await fillAccount(m, tester);
  await m.next();
  await tester.pumpAndSettle();
}

bool nextEnabled(Model m) => m.canNext;

void main() {
  testWidgets('the whole way by keyboard, and nothing starts without the tick', (tester) async {
    final (m, b) = await open(tester);

    /// Tabs until the focused control holds [text], then presses it.
    Future<void> press(String text, {LogicalKeyboardKey key = LogicalKeyboardKey.enter}) async {
      for (var i = 0; i < 60; i++) {
        final focused = FocusManager.instance.primaryFocus?.context;
        if (focused != null && find.descendant(of: find.byElementPredicate((e) => e == focused), matching: find.textContaining(text)).evaluate().isNotEmpty) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          return;
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      fail('the keyboard never reached "$text"');
    }

    await press('Next');
    expect(m.screen, Screen.disk);
    await press('Use the whole disk');
    expect(m.mode, 'erase');
    await press('Next');
    expect(m.screen, Screen.you);
    await fillAccount(m, tester);
    await press('Next');
    expect(m.screen, Screen.check);
    expect(find.text('Erase and install'), findsOneWidget);
    // Enter on arrival ticks nothing and starts nothing by itself.
    expect(m.canNext, isFalse);
    expect(b.installs, isEmpty);
    await press('Erase this disk', key: LogicalKeyboardKey.space);
    expect(m.confirmed, isTrue);
    await press('Erase and install');
    expect(m.screen, Screen.install);
    expect(b.installs.single.$2, 'stillwater9');
    expect(b.installs.single.$1.toString(), isNot(contains('stillwater9')));
  });

  testWidgets('the last tick is never scrolled out of sight', (tester) async {
    final (m, _) = await open(tester, size: const Size(1024, 600));
    await toCheck(m, tester);
    expect(find.text('This is right. Start installing.').hitTestable(), findsOneWidget);
  });

  testWidgets('a change after the tick takes the tick away', (tester) async {
    final (m, _) = await open(tester);
    await toCheck(m, tester);
    m.setConfirmed(true);
    await tester.tap(find.text('Change').first);
    await tester.pumpAndSettle();
    expect(m.screen, Screen.disk);
    expect(m.confirmed, isFalse);
    expect(m.plan, isNull);
  });

  testWidgets('a plan that is refused says why and can’t be started', (tester) async {
    final (m, b) = await open(tester);
    b.planError = 'The disk has changed since you chose it. Choose it again.';
    await toCheck(m, tester);
    expect(find.textContaining('has changed'), findsOneWidget);
    expect(find.text('Nothing on any disk was changed.'), findsOneWidget);
    m.setConfirmed(true);
    expect(m.canNext, isFalse);
    m.start();
    expect(b.installs, isEmpty);
  });

  testWidgets('beside Windows is held back with advice', (tester) async {
    final (m, b) = await open(tester);
    b.shrink = {'state': 'hibernated'};
    await m.next();
    await tester.pumpAndSettle();
    expect(m.mode, 'beside');
    expect(find.textContaining('hold Shift'), findsOneWidget);
    expect(m.canNext, isFalse);
    expect(find.byType(Slider), findsNothing);
    await tester.tap(find.text('Use the whole disk'));
    await tester.pumpAndSettle();
    expect(m.canNext, isTrue);
  });

  testWidgets('the split stays inside what Windows can give', (tester) async {
    final (m, _) = await open(tester);
    await m.next();
    await tester.pumpAndSettle();
    expect((m.splitMin, m.splitMax), (60, 420));
    expect(m.forgeGb, 300);
    expect(find.text('Windows and your files, 699 GB'), findsOneWidget);
    await tester.ensureVisible(find.byType(Slider));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Slider), const Offset(900, 0));
    await tester.pumpAndSettle();
    expect(m.forgeGb, 420);
  });

  testWidgets('install: progress raises the sun, and the key must be written down', (tester) async {
    final (m, b) = await open(tester);
    await toCheck(m, tester);
    m.setConfirmed(true);
    await m.next();
    await tester.pumpAndSettle();
    expect(m.canBack, isFalse);
    await m.go(Screen.welcome);
    expect(m.screen, Screen.install, reason: 'the install can’t be left');
    double sun() => tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('dawn'))).opacity;
    expect(sun(), 0);
    b.events.add({'type': 'step', 'group': 1, 'label': 'Copying'});
    b.events.add({'type': 'progress', 'percent': 50});
    await tester.pumpAndSettle();
    expect(find.text('50%'), findsOneWidget);
    expect(sun(), closeTo(0.45, 0.001));
    expect(find.text('Please don’t turn off the computer.'), findsOneWidget);
    b.events.add({'type': 'done', 'recovery_key': 'K7QD-M2XR-9HTA-WB4N-E3JV-C8PL-T6GF-R5YZ'});
    await tester.pumpAndSettle();
    expect(sun(), 1);
    expect(find.text('R5YZ'), findsOneWidget);
    expect(m.password, isEmpty);
    expect(m.canNext, isFalse);
    await m.next();
    expect(b.restarts, 0);
    await tester.ensureVisible(find.text('I have written it down'));
    await tester.tap(find.text('I have written it down'));
    await tester.pumpAndSettle();
    await m.next();
    expect(b.restarts, 1);
  });

  testWidgets('a failure says what state the disk is in and offers the log', (tester) async {
    final (m, b) = await open(tester);
    await toCheck(m, tester);
    m.setConfirmed(true);
    await m.next();
    b.events.add({'type': 'failed', 'message': 'rsync failed: no space', 'disk_state': 'Windows was made smaller.', 'log': '/var/log/crucible.log'});
    await tester.pumpAndSettle();
    expect(find.text('rsync failed: no space'), findsOneWidget);
    expect(find.text('Windows was made smaller.'), findsOneWidget);
    expect(find.text('Forge OS is installed'), findsNothing);
    await tester.tap(find.text('Show the log'));
    await tester.pumpAndSettle();
    expect(find.textContaining('exit 23'), findsOneWidget);
  });

  testWidgets('own partitions are chosen by name', (tester) async {
    final (m, _) = await open(tester);
    await m.next();
    await tester.pumpAndSettle();
    m.pickMode('own');
    await m.next();
    await tester.pumpAndSettle();
    expect(m.screen, Screen.partitions);
    expect(m.canNext, isFalse);
    m.edit(() {
      m.ownRoot = '/dev/nvme0n1p3';
      m.ownEsp = '/dev/nvme0n1p1';
    });
    expect(m.canNext, isTrue);
    expect(m.choice['mode'], {'kind': 'own', 'root': '/dev/nvme0n1p3', 'esp': '/dev/nvme0n1p1', 'boot': null, 'home': null});
  });

  testWidgets('language brings its likely keyboard and time zone, until chosen', (tester) async {
    final (m, b) = await open(tester);
    await m.setLanguage('en_IN.UTF-8');
    expect((m.timezone, m.layout, m.variant), ('Asia/Kolkata', 'in', 'eng'));
    await m.setKeyboard('de', '');
    await m.setLanguage('en_US.UTF-8');
    expect(m.layout, 'de');
    expect(b.keyboards, ['in:eng', 'de:']);
  });

  for (final dark in [true, false]) {
    for (final size in const [Size(1280, 800), Size(1024, 600)]) {
      // An overflowing layout fails a widget test by itself.
      testWidgets('every screen fits ${size.width.round()}×${size.height.round()} ${dark ? 'dark' : 'light'}', (tester) async {
        final (m, b) = await open(tester, size: size, dark: dark);
        await m.next();
        await tester.pumpAndSettle();
        m.pickMode('own');
        await m.next();
        await tester.pumpAndSettle();
        await m.back();
        await tester.pumpAndSettle();
        m.pickMode('beside');
        await toCheckFromDisk(m, tester);
        m.setConfirmed(true);
        await m.next();
        await tester.pumpAndSettle();
        b.events.add({'type': 'progress', 'percent': 61});
        await tester.pumpAndSettle();
        b.events.add({'type': 'done', 'recovery_key': 'K7QD-M2XR-9HTA-WB4N-E3JV-C8PL-T6GF-R5YZ'});
        await tester.pumpAndSettle();
        expect(m.screen, Screen.done);
      });
    }
  }

  testWidgets('reduced motion: nothing glides', (tester) async {
    final (m, _) = await open(tester, still: true);
    expect(tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('dawn'))).duration, Duration.zero);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'idle means no frames');
    expect(m.screen, Screen.welcome);
  });

  test('the live keyboard is set without losing the rest of forge.toml', () {
    expect(withKeyboard('autostart = ["forge-live-installer"]\n', 'de', ''), 'autostart = ["forge-live-installer"]\n\n[input]\nkeyboard_layout = "de"\nkeyboard_variant = ""\n');
    expect(withKeyboard('[input]\nnumlock = true\nkeyboard_layout = "us"\n[bar]\nx = 1\n', 'fr', ''),
        '[input]\nkeyboard_layout = "fr"\nkeyboard_variant = ""\nnumlock = true\n[bar]\nx = 1\n');
  });

  test('passwords and names are held to crucible-run’s rules', () {
    expect(passwordProblem('short', 'short', encrypt: false), isNotNull);
    expect(passwordProblem('pässwörter', 'pässwörter', encrypt: false), isNull);
    expect(passwordProblem('pässwörter', 'pässwörter', encrypt: true), isNotNull);
    expect(passwordProblem('stillwater9', 'stillwater8', encrypt: true), 'The two passwords are different.');
    expect(accountProblem('Asha', 'root', 'x'), isNotNull);
    expect(accountProblem('Asha', 'asha', 'a b'), isNotNull);
    expect(usernameFrom('Asha Rao'), 'asha');
    expect(usernameFrom('తెలుగు'), '');
  });

  testWidgets('what is sent is what crucible-core reads', (tester) async {
    // core/tests/safety.rs reads the same file into its own types.
    final (m, _) = await open(tester);
    await m.next();
    await tester.pumpAndSettle();
    m.hostname = 'forge-pc';
    m.timezone = 'Asia/Kolkata';
    await fillAccount(m, tester);
    final sent = <Json>[];
    for (final mode in ['erase', 'beside', 'own']) {
      m.pickMode(mode);
      m.setSplit(300);
      m.ownRoot = '/dev/nvme0n1p3';
      m.ownEsp = '/dev/nvme0n1p1';
      m.ownHome = '/dev/nvme0n1p4';
      m.formatHome = false;
      sent.add(m.choice);
    }
    expect(sent, jsonDecode(File('core/tests/choices.json').readAsStringSync()));
  });

  test('crucible-run that dies silently is a failure', () async {
    final b = LiveBackend(environment: {'CRUCIBLE_RUN': '/bin/true'});
    final events = await b.install({'x': 1}, 'pw').toList();
    expect(events.single['type'], 'failed');
  });

  // With real fonts and wallpapers, one picture a screen, to hold beside the
  // design: CRUCIBLE_SHOTS=DIR flutter test --update-goldens
  final shots = Platform.environment['CRUCIBLE_SHOTS'];
  testWidgets('pictures', skip: shots == null, (tester) async {
    Future<void> font(String family, String path) async {
      final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
      await loader.load();
    }

    await tester.runAsync(() async {
      await font('Plus Jakarta Sans', '/usr/share/fonts/plus-jakarta-sans/PlusJakartaSans-Variable.ttf');
      await font('MaterialIcons', Platform.environment['CRUCIBLE_ICONS']!);
    });

    // Tests draw shadows as solid shapes; the pictures want the real ones.
    debugDisableShadows = false;
    for (final (tag, size, dark) in const [('dark', Size(1280, 800), true), ('light', Size(1280, 800), false), ('small', Size(1024, 600), true)]) {
      final (m, b) = await open(tester, size: size, dark: dark, still: true);
      Future<void> shot(String name) async {
        await tester.pumpAndSettle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('$shots/$tag-$name.png'));
      }

      await m.setLanguage('en_IN.UTF-8');
      await tester.pumpAndSettle();
      await shot('0-welcome');
      await m.next();
      await tester.pumpAndSettle();
      await shot('1-disk');
      m.pickMode('own');
      await m.next();
      await tester.pumpAndSettle();
      await shot('1b-partitions');
      await m.back();
      m.pickMode('beside');
      await tester.pumpAndSettle();
      await m.next();
      await tester.pumpAndSettle();
      await fillAccount(m, tester);
      await shot('2-you');
      await m.next();
      await tester.pumpAndSettle();
      await shot('3-check');
      m.setConfirmed(true);
      await m.next();
      await tester.pumpAndSettle();
      b.events.add({'type': 'step', 'group': 1, 'label': 'Copying'});
      b.events.add({'type': 'progress', 'percent': 46});
      await tester.pumpAndSettle();
      await shot('4-install');
      b.events.add({'type': 'done', 'recovery_key': 'K7QD-M2XR-9HTA-WB4N-E3JV-C8PL-T6GF-R5YZ'});
      await tester.pumpAndSettle();
      await shot('5-done');
      await tester.pumpWidget(const SizedBox());

      final (f, g) = await open(tester, size: size, dark: dark, still: true);
      g.shrink = {'state': 'hibernated'};
      await f.next();
      await tester.pumpAndSettle();
      await shot('1c-blocked');
      f.pickMode('erase');
      await toCheckFromDisk(f, tester);
      f.setConfirmed(true);
      await f.next();
      g.events.add({'type': 'progress', 'percent': 34});
      g.events.add({
        'type': 'failed',
        'message': 'rsync failed: write failed, no space left on device (28)',
        'disk_state': 'The disk was already erased. Forge OS on it is incomplete and will not start. Run setup again to finish.',
        'log': '/var/log/crucible.log'
      });
      await tester.pumpAndSettle();
      await f.showLog();
      await tester.pumpAndSettle();
      await shot('6-failed');
      await tester.pumpWidget(const SizedBox());
    }
    debugDisableShadows = true;
  });
}

Future<void> toCheckFromDisk(Model m, WidgetTester tester) async {
  await m.next();
  await tester.pumpAndSettle();
  await fillAccount(m, tester);
  await m.next();
  await tester.pumpAndSettle();
}
