// "Finish setup" against a pretend system: nothing here runs or installs.
import 'package:firstheat/main.dart';
import 'package:firstheat/setup.dart';
import 'package:flutter/material.dart';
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

  Iterable<List<String>> get changes => calls.where((c) => c.first == 'pamac' || c.contains('remote-add'));

  Future<int> run(String command, List<String> args, void Function(String) onLine) async {
    calls.add([command, ...args]);
    switch (command) {
      case 'flatpak' when args.first == 'remotes':
        if (flathub) onLine('flathub');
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
    expect(explain(['error: unable to lock database']), contains('Another install'));
    expect(explain([]), 'It did not finish. Try again.');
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
