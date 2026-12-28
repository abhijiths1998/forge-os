// What Bloomery asks pamac to do, and how it reads what comes back. The
// runner is played by a mock channel: nothing is ever installed.

import 'package:bloomery/main.dart';
import 'package:bloomery/pamac.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'theme.dart';

const channel = MethodChannel('forge/store');
const codec = StandardMethodCodec();

Map<String, Object?> pkg(String name, {String installed = '', String version = '1', bool aur = false, String appName = '', String desc = 'A package'}) => {
      'name': name, 'appName': appName, 'appId': '', 'version': version, 'installedVersion': installed,
      'desc': desc, 'repo': aur ? '' : 'extra', 'icon': '', 'launchable': '', 'downloadSize': 1 << 20,
      'installedSize': 3 << 20, 'aur': aur,
    };

final ran = <List<String>>[];

/// The runner: [packages] for every query; "run" is only recorded.
void mockRunner({List<Map<String, Object?>> packages = const [], String? refuse}) {
  ran.clear();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'config':
        return {'aur': true};
      case 'updates':
        return {'repos': packages, 'aur': []};
      case 'run':
        ran.add(((call.arguments as Map)['args'] as List).cast<String>());
        if (refuse != null) throw PlatformException(code: 'run', message: refuse);
        return null;
      case 'icon':
      case 'details':
      case 'launch':
        return null;
      default:
        return packages;
    }
  });
}

/// The runner talking back.
Future<void> say(String method, Object arg) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
    .handlePlatformMessage(channel.name, codec.encodeMethodCall(MethodCall(method, arg)), (_) {});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('transactions', () {
    test('a name is one argument, whatever is in it', () async {
      mockRunner();
      final tx = Transactions();
      tx.add(Job('x', ['install', r'evil; rm -rf $HOME `id`']));
      await pumpEventQueue();
      expect(ran, [
        ['install', r'evil; rm -rf $HOME `id`']
      ]);
    });

    test('one at a time, in order; a failure does not stop the queue', () async {
      mockRunner();
      final tx = Transactions()
        ..add(Job('a', ['install', 'a']))
        ..add(Job('b', ['remove', 'b']));
      await pumpEventQueue();
      expect(ran.length, 1);
      expect(tx.pending('b'), isTrue);
      await say('txDone', 1);
      expect((tx.lastOk, tx.generation), (false, 1));
      await pumpEventQueue();
      expect(ran, [
        ['install', 'a'],
        ['remove', 'b']
      ]);
      await say('txDone', 0);
      expect((tx.lastOk, tx.busy), (true, false));
    });

    test('a runner that refuses is reported', () async {
      mockRunner(refuse: 'bad verb');
      final tx = Transactions()..add(Job('a', ['install', 'a']));
      await pumpEventQueue();
      expect((tx.busy, tx.lastOk, tx.log.last), (false, false, 'bad verb'));
    });

    test('a package called like a verb is not the verb', () async {
      mockRunner();
      final tx = Transactions()..add(Job('a', ['remove', 'upgrade']));
      expect(tx.pending('remove'), isFalse);
      expect(tx.upgrading, isFalse);
      tx.add(Job('u', ['upgrade', '--aur']));
      expect(tx.upgrading, isTrue);
    });

    test('pamac\'s redrawn progress lines keep their last state', () async {
      mockRunner();
      final tx = Transactions()..add(Job('a', ['install', 'a']));
      await say('txOutput', 'Downloading 10%\rDownloading 90%');
      expect(tx.log.last, 'Downloading 90%');
      await say('txOutput', 'Checking 50%\rChecking 100%\r');
      expect(tx.log.last, 'Checking 100%');
    });
  });

  group('packages', () {
    test('read what the runner sends', () {
      final p = Package(pkg('gimp', installed: '1', version: '2', appName: 'GIMP'));
      expect((p.title, p.installed, p.hasUpdate, p.str('license')), ('GIMP', true, true, ''));
      expect(p.list('depends'), isEmpty);
      expect(Package(pkg('x')).title, 'x');
    });

    test('sizes', () {
      expect([0, -1, 500, 1536, 1 << 20, 5 << 30].map(formatSize), ['', '', '500 B', '1.5 KB', '1.0 MB', '5.0 GB']);
    });
  });

  group('window', () {
    final packages = [
      pkg('gimp', appName: 'GNU Image Manipulation Program', desc: 'A very long description ' * 8),
      pkg('a-package-with-a-very-long-name-that-never-ends-git', installed: '1.2.3.r456.gabcdef-1', version: '1.2.4.r789.g0123456-1'),
      pkg('yay', aur: true, installed: '1', version: '2'),
    ];
    for (final size in const [Size(800, 560), Size(1180, 760)]) {
      for (final dark in [false, true]) {
        testWidgets('every page fits at ${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          useTheme(dark: dark);
          mockRunner(packages: packages);
          await tester.pumpWidget(const StoreApp());
          await tester.pumpAndSettle();
          for (final page in ['Installed', 'Updates', 'Games', 'Discover']) {
            await tester.tap(find.text(page).first);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: page);
          }
          await tester.tap(find.text('GNU Image Manipulation Program').first);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'details');
        });
      }
    }

    testWidgets('typing over a search keeps what was typed', (tester) async {
      tester.view.physicalSize = const Size(1180, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      mockRunner(packages: packages);
      await tester.pumpWidget(const StoreApp());
      await tester.enterText(find.byType(TextField).first, 'gimp');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextField).first, 'y');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, 'y');
    });
  });
}
