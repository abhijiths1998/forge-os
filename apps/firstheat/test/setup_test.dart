// "Finish setup" against a pretend system: nothing here runs or installs.
import 'package:firstheat/main.dart';
import 'package:firstheat/setup.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'theme.dart';

class Fake {
  Fake({this.flathub = false, Set<String>? installed, this.online = true}) : installed = installed ?? {};
  bool flathub;
  bool online;
  final Set<String> installed;
  final calls = <List<String>>[];
  /// When set, pamac and flatpak remote-add fail, saying this.
  String? error;

  /// What forge-nvidia would find; null: no card (or no forge-nvidia).
  ({bool supported, bool ready})? card;
  /// Names no repository has.
  Set<String> unknown = {};
  /// What forge-nvidia install ends with, when it isn't fine.
  (int, String)? nvidiaFails;

  Iterable<List<String>> get changes =>
      calls.where((c) => c.first == 'pamac' || c.first == 'pkexec' || c.contains('remote-add'));

  Future<int> run(String command, List<String> args, void Function(String) onLine) async {
    calls.add([command, ...args]);
    switch (command) {
      case 'flatpak' when args.first == 'remotes':
        if (flathub) onLine('flathub');
      case 'forge-nvidia':
        if (card == null) return 127;
        onLine('{"found":true,"name":"NVIDIA GeForce Test","supported":${card!.supported},'
            '"ready":${card!.ready},"tested":"610.57.04-1"}');
      case 'pkexec':
        if (nvidiaFails case (final code, final line)) {
          onLine(line);
          return code;
        }
        card = (supported: true, ready: true);
        onLine('The NVIDIA driver is ready. Restart to use it.');
      case 'pacman' when args.first == '-Sp':
        final targets = args.skip(4).toList();
        final gone = targets.where(unknown.contains).toList();
        for (final g in gone) {
          onLine('error: target not found: $g');
        }
        if (gone.isNotEmpty) return 1;
        for (var i = 0; i < targets.length; i++) {
          onLine('${100 << 20}');
        }
      case 'pacman':
        final missing = args.skip(1).where((p) => !installed.contains(p)).toList();
        missing.forEach(onLine);
        return missing.isEmpty ? 0 : 127;
      case 'nmcli':
        onLine(online ? 'full' : 'none');
      default:
        if (error != null) {
          onLine(error!);
          return 1;
        }
        if (command == 'pamac') {
          onLine('Installing...');
          installed.addAll(args.sublist(1, args.length - 1));
        } else {
          flathub = true;
        }
    }
    return 0;
  }
}

Future<Setup> finished(Fake fake, {bool extras = false}) async {
  final s = Setup(fake.run);
  s.choose(SetupStep.extras, extras);
  await s.finish();
  return s;
}

void main() {
  test('adds Flathub for the user and installs what is missing, asking once', () async {
    final fake = Fake(installed: {'gst-libav', 'loupe'});
    final s = await finished(fake, extras: true);
    expect(fake.changes.map((c) => c.join(' ')), [
      'flatpak remote-add --user --if-not-exists flathub $flathubRepo',
      'pamac install gst-plugins-good gst-plugins-bad gst-plugins-ugly gnome-text-editor file-roller papers '
          'gnome-calculator gparted seahorse --no-confirm',
    ]);
    expect(s.state.values, everyElement(SetupState.done));
    expect(s.result, 'Setup is done.');
  });

  test('what is there already is left alone, extras only when chosen', () async {
    final fake = Fake(flathub: true, installed: codecPackages.toSet());
    final s = await finished(fake);
    expect(fake.changes, isEmpty);
    expect(s.state[SetupStep.codecs], SetupState.done);
    expect(s.state[SetupStep.extras], SetupState.missing);
    expect(s.result, 'Everything you chose is already set up.');
  });

  test('offline: nothing is tried, and it says what was skipped', () async {
    final fake = Fake(online: false);
    final s = await finished(fake);
    expect(fake.changes, isEmpty);
    expect(s.state[SetupStep.flathub], SetupState.skipped);
    expect(s.state[SetupStep.codecs], SetupState.skipped);
    expect(s.note[SetupStep.codecs], contains('no internet'));
    expect(s.result, contains('2 of 2 steps did not happen'));
    fake.online = true;
    await s.finish();
    expect(s.result, 'Setup is done.');
  });

  test('a failure is said in plain words', () async {
    final s = await finished(Fake()..error = 'Error: Failed to retrieve some files');
    expect(s.state[SetupStep.flathub], SetupState.failed);
    expect(s.state[SetupStep.codecs], SetupState.failed);
    expect(s.note[SetupStep.codecs], 'The download failed. Check the internet connection and try again.');
    expect(explain(['==> Authorization failed: not authorized']), contains('password'));
    // As pamac says it without a network, its agent's line first.
    expect(explain(['Registering authentication agent', 'Preparing...', 'Error: failed to retrieve some files']), contains('internet'));
    expect(explain(['error: unable to lock database']), contains('Another install'));
    expect(explain([]), 'It did not finish. Try again.');
  });

  test('what pamac says about having no terminal is not shown', () async {
    const line = "Error creating textual authentication agent: Error opening current controlling terminal for the process "
        "(`/dev/tty'): No such device or address (polkit-error-quark, 0)";
    final s = Setup(Fake(flathub: true).run);
    final shown = <String>{};
    s.addListener(() => shown.add(s.progress));
    await s.finish();
    expect(shown, contains('Installing...'));
    final quiet = Setup((Fake(flathub: true)..error = line).run)..addListener(() => shown.add('x'));
    await quiet.finish();
    expect(quiet.progress, isNot(contains('textual')));
    expect(quiet.note[SetupStep.codecs], 'It did not finish. Try again.');
  });

  const groups = [
    Group('gaming', 'Gaming', 'Games and their tools.', ['steam', 'lutris', 'cinder']),
    Group('office', 'Office', 'Documents.', ['libreoffice-fresh']),
  ];

  test('the list of groups is read, and a broken one offers nothing', () {
    final real = loadGroups('../../packages/forge-groups/groups.json');
    expect(real.map((g) => g.id), ['gaming', 'developer', 'office', 'ai', 'brave', 'asian-fonts']);
    expect(real.first.packages, containsAll(['steam', 'lutris', 'heroic-games-launcher-bin', 'cinder']));
    expect(loadGroups('/nonexistent'), isEmpty);
    expect(loadGroups('pubspec.yaml'), isEmpty);
  });

  test('groups: unchecked, sized by pacman, one pamac run with the rest', () async {
    final fake = Fake(flathub: true, installed: {'lutris', 'libreoffice-fresh'});
    final s = Setup(fake.run, groups);
    await s.start();
    expect(s.chosen['gaming'], isFalse);
    expect(s.state['gaming'], SetupState.missing);
    expect(s.state['office'], SetupState.done);
    expect(s.sizes['gaming'], (bytes: 200 << 20, partly: false));
    expect(s.sizes.containsKey('office'), isFalse);
    expect(fake.changes, isEmpty);
    s.choose('gaming', true);
    await s.finish();
    expect(fake.changes.map((c) => c.join(' ')),
        ['pamac install gst-plugins-good gst-plugins-bad gst-plugins-ugly gst-libav steam cinder --no-confirm']);
    expect(s.state['gaming'], SetupState.done);
    expect(s.result, 'Setup is done.');
  });

  test('a name pacman does not know leaves the size of the rest', () async {
    final s = Setup((Fake()..unknown = {'cinder'}).run, groups);
    await s.start();
    expect(s.sizes['gaming'], (bytes: 200 << 20, partly: true));
    expect(sizeText(3 << 29), '1.5 GB');
    expect(sizeText(1), '1 MB');
  });

  test('NVIDIA: offered only for a card without its driver, installed before the groups', () async {
    for (final card in [null, (supported: true, ready: true), (supported: false, ready: false)]) {
      final s = Setup((Fake()..card = card).run);
      await s.check();
      expect(s.state.containsKey(nvidiaKey), isFalse, reason: '$card');
    }
    final fake = Fake(flathub: true, installed: codecPackages.toSet())..card = (supported: true, ready: false);
    final s = Setup(fake.run, groups);
    await s.check();
    expect(s.chosen[nvidiaKey], isFalse);
    s.choose(nvidiaKey, true);
    s.choose('office', true);
    await s.finish();
    expect(fake.changes.map((c) => c.join(' ')),
        ['pkexec forge-nvidia install', 'pamac install libreoffice-fresh --no-confirm']);
    expect(s.state[nvidiaKey], SetupState.done);
  });

  test('NVIDIA: what went wrong is what forge-nvidia said', () async {
    Future<String?> fail(int code, String line) async {
      final s = Setup((Fake()..card = (supported: true, ready: false)..nvidiaFails = (code, line)).run);
      await s.check();
      s.choose(nvidiaKey, true);
      await s.finish();
      expect(s.state[nvidiaKey], SetupState.failed);
      return s.note[nvidiaKey];
    }

    expect(await fail(1, 'The driver was NOT built for kernel 6.20.'), 'The driver was NOT built for kernel 6.20.');
    expect(await fail(126, 'Error executing command as another user: Request dismissed'), contains('password'));
  });

  for (final dark in [false, true]) {
    testWidgets('games, the other groups and NVIDIA on the page, ${dark ? 'dark' : 'light'}', (tester) async {
      for (final size in const [Size(640, 480), Size(980, 760)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        useTheme(dark: dark);
        final fake = Fake(installed: {'libreoffice-fresh'})..card = (supported: true, ready: false);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(WelcomeApp(runner: fake.run, groups: groups));
        await tester.pumpAndSettle();
        expect(find.text('Everything for games'), findsOneWidget);
        expect(find.text('300 MB to download'), findsOneWidget);
        expect(find.text('Installed'), findsOneWidget);
        expect(find.text('NVIDIA driver'), findsOneWidget);
        expect(find.text('Finish setup').hitTestable(), findsOneWidget, reason: 'always in view');
        // By keyboard: Tab to the first switch (the games'), then Space.
        for (var i = 0; i < 12 && FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Switch>() == null; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(find.byType(Switch).first).value, isTrue);
        expect(find.text('About 300 MB to download'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('a card that is too old is said, not offered', (tester) async {
    final fake = Fake()..card = (supported: false, ready: false);
    await tester.pumpWidget(WelcomeApp(runner: fake.run));
    await tester.pumpAndSettle();
    expect(find.textContaining('too old'), findsOneWidget);
    expect(find.text('NVIDIA driver'), findsNothing);
  });

  for (final dark in [false, true]) {
    testWidgets('the page shows it all, ${dark ? 'dark' : 'light'}', (tester) async {
      tester.view.physicalSize = const Size(640, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      useTheme(dark: dark);
      final fake = Fake(installed: codecPackages.toSet())..error = 'Error: target not found';
      await tester.pumpWidget(WelcomeApp(runner: fake.run));
      await tester.pumpAndSettle();
      expect(find.text('Already set up'), findsOneWidget);
      expect(find.textContaining('NVIDIA'), findsNothing);
      expect(fake.changes, isEmpty, reason: 'nothing before Finish setup');
      await tester.ensureVisible(find.text('Finish setup'));
      await tester.tap(find.text('Finish setup'));
      await tester.pumpAndSettle();
      expect(find.textContaining('not found in the software sources'), findsOneWidget);
      expect(find.textContaining('did not happen'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
