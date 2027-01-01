import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crucible/app.dart';
import 'package:crucible/backend.dart';
import 'package:crucible/look.dart';
import 'package:crucible/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

import 'fake.dart';

const walls = '../../de/session/wallpapers/ForgeStillWater/contents/times';

/// The list Forge OS ships, as the screens read it.
Future<List<Json>> shipped() => LiveBackend(environment: {'FORGE_GROUPS': '../../packages/forge-groups/groups.json'}).groups();

Future<(Model, FakeBackend)> open(WidgetTester tester,
    {Size size = const Size(1280, 800), bool dark = true, bool? still, bool atStart = false, int? accent, List<Json> offered = const [], int windowsGb = 999}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final backend = FakeBackend()..offered = offered..windowsGb = windowsGb;
  final model = Model(backend);
  addTearDown(model.dispose);
  await model.load(poll: false);
  if (Platform.environment['CRUCIBLE_SHOTS'] != null) {
    // Loaded before the first frame: a load begun on the test's own clock
    // can't be waited for.
    await tester.runAsync(() async {
      for (final name in ['night', 'dawn', 'day']) {
        final loaded = Completer<void>();
        ResizeImage(FileImage(File('$walls/$name.jpg')), width: 1920)
            .resolve(ImageConfiguration.empty)
            .addListener(ImageStreamListener((_, _) => loaded.isCompleted ? null : loaded.complete(), onError: (e, _) => loaded.completeError(e)));
        await loaded.future;
      }
    });
  }
  Widget app = CrucibleApp(model: model, palette: ForgePalette.of(forgeGlass.copyWith(dark: dark, accent: accent == null ? null : Color(accent))), wallpapers: walls, still: still);
  if (Platform.environment['CRUCIBLE_SHOTS'] != null && ForgePalette.onForgeGlass) {
    // In the pictures, stand in for the compositor, which puts the wallpaper
    // behind the window.
    app = Stack(textDirection: TextDirection.ltr, fit: StackFit.expand, children: [Image.file(File('$walls/${dark ? 'night' : 'day'}.jpg'), fit: BoxFit.cover, cacheWidth: 1920), app]);
  }
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
  if (!atStart) {
    await model.next();
    await tester.pumpAndSettle();
  }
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
  testWidgets('the kind of computer reaches setup in the words its tool takes', (tester) async {
    final (m, b) = await open(tester);
    await toCheck(m, tester);
    // forge-tier choices says t2; forge-tier apply and crucible-core take 2.
    expect(m.tier, 't2');
    expect(b.lastChoice!['tier'], '2');
  });

  testWidgets('looking again keeps the disk, wherever it is in the list', (tester) async {
    final (m, b) = await open(tester);
    m.pickDisk(1);
    final picked = m.chosen!['id'];
    b.reversed = true;
    await m.rescan();
    await tester.pumpAndSettle();
    expect(m.disk, 0);
    expect(jsonEncode(m.chosen!['id']), jsonEncode(picked));
  });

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

  testWidgets('the first screen: install, or try it first', (tester) async {
    final (m, b) = await open(tester, atStart: true);
    expect(m.screen, Screen.start);
    expect(find.text('Next'), findsNothing);
    expect(find.text('Try it first'), findsOneWidget);
    await tester.tap(find.text('Connect to Wi-Fi'));
    await tester.tap(find.text('Larger text'));
    await tester.pumpAndSettle();
    expect(b.wifiOpened, 1);
    expect(MediaQuery.textScalerOf(tester.element(find.text('Try it first'))).scale(10), 12.5);
    await tester.tap(find.text('Install Forge OS'));
    await tester.pumpAndSettle();
    expect(m.screen, Screen.welcome);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(m.screen, Screen.start);
  });

  testWidgets('a time zone is found by typing its city or its country', (tester) async {
    final (m, _) = await open(tester);
    final field = find.descendant(of: find.byType(SearchSelect), matching: find.byType(EditableText));
    Future<void> typed(String words) async {
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(field).controller.selection.isCollapsed, false, reason: 'the first letter replaces the name');
      await tester.enterText(field, words);
      await tester.pumpAndSettle();
      // How Enter in a text field reaches Flutter on Linux.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    await typed('india');
    expect(m.timezone, 'Asia/Kolkata');
    expect(tester.widget<EditableText>(field).controller.text, startsWith('Kolkata, India'));
    await typed('lond');
    expect(m.timezone, 'Europe/London');
    // Something that is nowhere changes nothing, and does not stay there.
    await typed('atlantis');
    expect(m.timezone, 'Europe/London');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, startsWith('London'));
  });

  testWidgets('larger text still fits a small screen', (tester) async {
    final (m, _) = await open(tester, size: const Size(1024, 600), atStart: true);
    m.toggleLargeText();
    await toCheckFromStart(m, tester);
    expect(tester.takeException(), isNull);
    expect(find.text('This is right. Start installing.').hitTestable(), findsOneWidget);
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

  testWidgets('free space beside Windows is in both bars', (tester) async {
    final (m, _) = await open(tester, windowsGb: 800);
    await m.next();
    await tester.pumpAndSettle();
    expect(m.mode, 'beside');
    expect(find.textContaining('Free, '), findsNWidgets(2));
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

  testWidgets('a failure after the disk was locked still shows the recovery key', (tester) async {
    final (m, b) = await open(tester);
    await toCheck(m, tester);
    m.setConfirmed(true);
    await m.next();
    b.events.add({'type': 'key', 'recovery_key': 'K7QD-M2XR-9HTA-WB4N-E3JV-C8PL-T6GF-R5YZ'});
    b.events.add({'type': 'failed', 'message': 'rsync failed: no space', 'disk_state': 'What was on it is gone.', 'log': '/var/log/crucible.log'});
    await tester.pumpAndSettle();
    expect(m.screen, Screen.failed);
    expect(find.text('R5YZ'), findsOneWidget);
    // Neither way off the screen until it is written down.
    expect(m.canNext, isFalse);
    await m.next();
    await m.startOver();
    expect((b.restarts, m.screen), (0, Screen.failed));
    await tester.ensureVisible(find.text('I have written it down'));
    await tester.tap(find.text('I have written it down'));
    await tester.pumpAndSettle();
    await m.next();
    expect(b.restarts, 1);
  });

  testWidgets('a disk that would not close after the check is still installed', (tester) async {
    final (m, b) = await open(tester);
    await toCheck(m, tester);
    m.setConfirmed(true);
    await m.next();
    b.events.add({'type': 'done', 'recovery_key': null, 'note': 'Forge OS is installed, but the disk would not close. Restart now.'});
    await tester.pumpAndSettle();
    expect(m.screen, Screen.done);
    expect(find.text('Forge OS is installed, but the disk would not close. Restart now.'), findsOneWidget);
  });

  test('a log only root can read is asked for through crucible-run', () async {
    final stand = File('${Directory.systemTemp.createTempSync('crucible').path}/run')..writeAsStringSync('#!/bin/sh\necho "asked for \$1"\n');
    Process.runSync('chmod', ['700', stand.path]);
    final b = LiveBackend(environment: {'CRUCIBLE_RUN': stand.path});
    expect(await b.readLog('${stand.parent.path}/not-readable'), 'asked for log\n');
    stand.parent.deleteSync(recursive: true);
  });

  testWidgets('partitions made in the editor never turn "set it up myself" into erasing the disk', (tester) async {
    final (m, b) = await open(tester);
    m.pickMode('own');
    await m.go(Screen.partitions);
    // The editor changed the table: the same disk, with another hash.
    b.tableHash = 'changed';
    await m.rescan();
    await tester.pumpAndSettle();
    expect((m.mode, m.screen), ('own', Screen.partitions));
    // Another disk in its place: what to do with it is asked again.
    b.serial = 'another';
    await m.rescan();
    await tester.pumpAndSettle();
    expect(m.screen, Screen.disk);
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

  testWidgets('Secure Boot on stops at the first screen with how to turn it off', (tester) async {
    final (model, backend) = await open(tester);
    expect(model.canNext, isTrue);
    backend.secureBoot = 'Secure Boot is on. Restart and turn it off.';
    await model.load(poll: false);
    await tester.pumpAndSettle();
    // The page's own numbered steps (docs/design/crucible).
    expect(find.text('Turn off Secure Boot first'), findsOneWidget);
    expect(find.text('2. Turn Secure Boot off and save.'), findsOneWidget);
    expect(model.canNext, isFalse);
    await model.next();
    expect(model.screen, Screen.welcome);
  });

  testWidgets('a name the system uses is refused while typing', (tester) async {
    final (model, _) = await open(tester);
    await model.next();
    await model.next();
    await fillAccount(model, tester);
    expect(model.youProblem, isNull);
    model.edit(() => model.username = 'power');
    await tester.pumpAndSettle();
    expect(model.youProblem, contains('used by the system'));
    expect(model.canNext, isFalse);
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

  testWidgets('program groups: nothing ticked, the ticked ones are planned, by keyboard too', (tester) async {
    final list = (await tester.runAsync(shipped))!;
    expect([for (final g in list) g['id']], ['gaming', 'developer', 'office', 'ai', 'brave', 'asian-fonts']);
    final (m, b) = await open(tester, offered: list);
    await m.next();
    await tester.pumpAndSettle();
    await m.next();
    await tester.pumpAndSettle();
    await fillAccount(m, tester);
    await m.next();
    await tester.pumpAndSettle();
    expect((m.screen, m.step), (Screen.programs, 3));
    expect(find.text('What do you want to use it for?'), findsOneWidget);
    expect(find.text('Programs'), findsOneWidget);
    expect(find.textContaining('later in Welcome'), findsOneWidget);
    expect(m.picked, isEmpty);
    expect(m.choice.containsKey('groups'), isFalse);
    // The first tick has the keyboard.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Asian fonts'));
    await tester.tap(find.text('Office'));
    await tester.pumpAndSettle();
    expect(m.picked, contains('office'));
    await tester.tap(find.text('Office'));
    await tester.pumpAndSettle();
    await m.next();
    await tester.pumpAndSettle();
    expect(m.screen, Screen.check);
    expect(b.lastChoice!['groups'], ['gaming', 'asian-fonts']);
    expect(find.text('gaming, asian-fonts, downloaded while setting up'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Change programs'));
    await tester.pumpAndSettle();
    expect((m.screen, m.picked.length), (Screen.programs, 2));
    await m.back();
    await tester.pumpAndSettle();
    expect(m.screen, Screen.you);
  });

  testWidgets('no list of groups: no such screen or step', (tester) async {
    final (m, _) = await open(tester);
    await toCheck(m, tester);
    expect(m.screen, Screen.check);
    expect(find.text('Programs'), findsNothing);
    await m.back();
    expect(m.screen, Screen.you);
  });

  test('a list that is missing or broken offers nothing', () async {
    final dir = Directory.systemTemp.createTempSync('crucible-groups');
    addTearDown(() => dir.deleteSync(recursive: true));
    Future<List<Json>> read(String path) => LiveBackend(environment: {'FORGE_GROUPS': path}).groups();
    expect(await read('${dir.path}/none'), isEmpty);
    final file = File('${dir.path}/groups.json');
    for (final broken in ['', '{', '[]', '{"groups": 1}', '{"groups": [{"id": "x"}]}']) {
      file.writeAsStringSync(broken);
      expect(await read(file.path), isEmpty, reason: broken);
    }
  });

  testWidgets('no network is said, with the way to Wi-Fi', (tester) async {
    final (m, b) = await open(tester, offered: (await tester.runAsync(shipped))!);
    m.machine = const Machine(network: 'Not connected');
    await m.go(Screen.programs);
    await tester.pumpAndSettle();
    expect(find.textContaining('No network connection'), findsOneWidget);
    await tester.ensureVisible(find.text('Connect to Wi-Fi'));
    await tester.tap(find.text('Connect to Wi-Fi'));
    expect(b.wifiOpened, 1);
    expect(m.canNext, isTrue);
  });

  for (final size in const [Size(1366, 768), Size(1280, 800), Size(1024, 600)]) {
    for (final large in [false, true]) {
      testWidgets('the programs fit ${size.width.round()}×${size.height.round()}${large ? ', larger text' : ''}', (tester) async {
        final (m, _) = await open(tester, size: size, offered: (await tester.runAsync(shipped))!);
        if (large) m.toggleLargeText();
        await m.go(Screen.programs);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // Nothing to scroll for on the screens setup is made for.
        if (!large && size.height > 700) {
          final scroll = tester.state<ScrollableState>(find.byType(Scrollable).last).position;
          expect(scroll.maxScrollExtent, 0);
        }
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
    expect(passwordProblem('stillwater~9', 'stillwater~9', encrypt: true, layout: 'de'), contains('~'));
    expect(passwordProblem('stillwater~9', 'stillwater~9', encrypt: true), isNull);
    // The same signs, keyboard by keyboard, as the part that runs as root.
    final rust = File('core/src/choice.rs').readAsStringSync();
    final list = rust.substring(rust.indexOf('AWKWARD_AT_UNLOCK'), rust.indexOf('RESERVED_USERS'));
    final theirs = {for (final m in RegExp(r'\("(\w+)", "(\w*)", "([^"]*)",').allMatches(list)) '${m[1]}/${m[2]}': m[3]};
    expect({for (final e in awkwardAtUnlock.entries) e.key: e.value.$1}, theirs);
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
    expect(sent, jsonDecode(File('core/tests/choices.json').readAsStringSync())..[0].remove('groups'));
    m.offered = [{'id': 'office'}];
    m.picked.add('office');
    m.pickMode('erase');
    expect(m.choice, jsonDecode(File('core/tests/choices.json').readAsStringSync())[0]);
  });

  test('lib/ holds no colour of its own', () {
    final literal = RegExp(r'Color\(\s*0x|Color\.from|\bColors\.(?!transparent\b)\w+|HSLColor|HSVColor');
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final found = [for (final (i, line) in file.readAsLinesSync().indexed) if (literal.hasMatch(line)) '${file.path}:${i + 1}: ${line.trim()}'];
      expect(found, isEmpty);
    }
  });

  test('lib/ holds no colour of its own', () {
    final literal = RegExp(r'Color\(\s*0x|Color\.from|\bColors\.(?!transparent\b)\w+|HSLColor|HSVColor');
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final found = [for (final (i, line) in file.readAsLinesSync().indexed) if (literal.hasMatch(line)) '${file.path}:${i + 1}: ${line.trim()}'];
      expect(found, isEmpty);
    }
  });

  test('off the live medium nothing real is started, with or without stand-ins', () async {
    final root = Directory.systemTemp.createTempSync('crucible-root');
    addTearDown(() => root.deleteSync(recursive: true));
    final started = <String>[];
    Future<void> spy(String program, List<String> arguments) async => started.add([program, ...arguments].join(' '));
    LiveBackend backend() => LiveBackend(environment: {}, root: root.path, launch: spy);
    Future<void> refused() async {
      final b = backend();
      await b.restart();
      await b.openPartitionEditor();
      await expectLater(b.openWifi(), throwsA(isA<BackendError>()));
      await expectLater(b.probe(), throwsA(isA<BackendError>()));
      await expectLater(b.inspect(), throwsA(isA<BackendError>()));
      await expectLater(b.plan({}, []), throwsA(isA<BackendError>()));
      final events = await b.install({}, 'x').toList();
      expect(events.single['message'], LiveBackend.offMedium);
      expect(started, isEmpty);
    }

    await refused();
    // Another Arch live stick is not ours.
    Directory('${root.path}/run/archiso/airootfs').createSync(recursive: true);
    File('${root.path}/proc/cmdline')
      ..createSync(recursive: true)
      ..writeAsStringSync('archisobasedir=arch quiet\n');
    await refused();
    File('${root.path}/proc/cmdline').writeAsStringSync('archisobasedir=forge quiet\n');
    await backend().restart();
    await backend().openPartitionEditor();
    await backend().openWifi();
    expect(started, ['sh -c ${LiveBackend.restartCommand}', 'sudo -n env WAYLAND_DISPLAY=/run/user/1000/wayland-1 GDK_BACKEND=wayland gparted', 'temper --page network']);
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

    final groups = (await tester.runAsync(shipped))!;
    // Tests draw shadows as solid shapes; the pictures want the real ones.
    debugDisableShadows = false;
    // The desktop's themes: dusk, day and a violet accent.
    for (final (tag, size, dark, accent) in const [
      ('dusk', Size(1280, 800), true, 0xFFF4B08F),
      ('day', Size(1280, 800), false, 0xFF1F6D6B),
      ('violet', Size(1280, 800), true, 0xFF7F8EF5),
      ('small', Size(1024, 600), true, 0xFFF4B08F),
    ]) {
      final (m, b) = await open(tester, size: size, dark: dark, accent: accent, still: true, atStart: true, offered: groups);
      Future<void> shot(String name) async {
        await tester.pumpAndSettle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('$shots/$tag-$name.png'));
      }

      await shot('00-start');
      await m.next();
      await tester.pumpAndSettle();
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
      if (m.offered.isNotEmpty) {
        await shot('2b-programs');
        final machine = m.machine;
        m.machine = const Machine(network: 'Not connected');
        m.pickGroup('office', true);
        await shot('2b-programs-offline');
        m.machine = machine;
        await m.next();
        await tester.pumpAndSettle();
      }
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

      final (f, g) = await open(tester, size: size, dark: dark, accent: accent, still: true);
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

Future<void> toCheckFromStart(Model m, WidgetTester tester) async {
  await m.next();
  await tester.pumpAndSettle();
  await toCheck(m, tester);
}

Future<void> toCheckFromDisk(Model m, WidgetTester tester) async {
  await m.next();
  await tester.pumpAndSettle();
  await fillAccount(m, tester);
  await m.next();
  await tester.pumpAndSettle();
}
