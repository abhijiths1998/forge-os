// The client against the mock daemon on a private bus.
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weld/src/capabilities.dart';
import 'package:weld/src/cli.dart';
import 'package:weld/src/client.dart';
import 'package:weld/src/kconfig.dart';
import 'package:weld/src/model.dart';
import 'package:weld/src/settings.dart';

import 'support/mock_kdc.dart';

Future<void> until(bool Function() done, [String? what]) async {
  for (var i = 0; i < 300; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('never happened: ${what ?? ''}');
}

Matcher weldError(String part) => throwsA(isA<WeldError>().having((e) => e.message, 'message', contains(part)));

void main() {
  late Directory dir, sockets;
  late DBusServer server;
  late DBusAddress address;
  late MockKdc mock;
  late WeldClient client;
  MockDevice phone(int state) => MockDevice('phone1', 'Pixel', pairState: state);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('weld-test');
    sockets = socketDir();
    server = DBusServer();
    address = await server.listenAddress(DBusAddress.unix(dir: sockets));
    mock = MockKdc(address);
    await mock.start();
    client = WeldClient(
        bus: DBusClient(address),
        config: KdcConfig('${dir.path}/config'),
        settings: WeldSettings(File('${dir.path}/weld.json')),
        installed: () => false,
        daemonPid: () async => pid)
      ..pollEvery = const Duration(milliseconds: 20);
  });

  tearDown(() async {
    await client.close();
    await mock.stop();
    await server.close();
    dir.deleteSync(recursive: true);
    sockets.deleteSync(recursive: true);
  });

  test('reads a paired phone', () async {
    final d = phone(3)
      ..players = ['Spotify']
      ..player = 'Spotify'
      ..title = 'A song'
      ..playing = true
      ..commands = {'k': {'name': 'Torch', 'command': 'x'}}
      ..sinks = [{'name': 's1', 'description': 'Speaker', 'volume': 10, 'maxVolume': 100}]
      ..notifications['1'] = MockNotification('Chat', 'Sam', 'hello', reply: true);
    await mock.add(d);
    await client.start();
    final c = client.devices['phone1']!;
    expect(client.state, DaemonState.running);
    expect(client.announcedName, 'desk');
    expect(c.name, 'Pixel');
    expect(c.paired && c.reachable, isTrue);
    expect(c.battery, 72);
    expect(c.playing!.title, 'A song');
    expect(c.theirCommands.single.name, 'Torch');
    expect(c.sinks.single.label, 'Speaker');
    expect(c.notifications.single.replyable, isTrue);
    expect(c.key, isEmpty, reason: 'the key is only for pairing');
  });

  test('devices appear, change and go', () async {
    await client.start();
    expect(client.devices, isEmpty);
    final d = phone(0);
    await mock.add(d);
    await until(() => client.devices['phone1']?.name == 'Pixel', 'appears');
    d.name = 'Renamed';
    await mock.changed(d);
    await until(() => client.devices['phone1']?.name == 'Renamed', 'renamed');
    await mock.remove('phone1');
    await until(() => client.devices.isEmpty, 'gone');
  });

  group('pairing', () {
    test('asking applies the safe defaults first and shows the key', () async {
      await mock.add(phone(0));
      await client.start();
      await client.requestPairing('phone1');
      final risky = {for (final c in capabilities.where((c) => c.safeOff)) ...c.plugins}
          .intersection(allPlugins.toSet());
      final asked = mock.calls.indexWhere((c) => c == 'phone1 device.requestPairing');
      for (final plugin in risky) {
        final off = mock.calls.indexWhere((c) => c == 'phone1 device.setPluginEnabled $plugin false');
        expect(off, inInclusiveRange(0, asked - 1), reason: plugin);
      }
      expect(client.config.autoClipboard('phone1'), isFalse);
      expect(client.devices['phone1']!.pairing, Pairing.requested);
      expect(client.devices['phone1']!.key, '1A2B3C4D');
    });

    test('a request from the phone is never accepted by itself', () async {
      await client.start();
      await mock.add(phone(2));
      await until(() => client.devices['phone1']?.pairing == Pairing.requestedByPeer);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mock.calls.where((c) => c.contains('acceptPairing')), isEmpty);
      await client.acceptPairing('phone1');
      final d = client.devices['phone1']!;
      expect(d.paired, isTrue);
      expect(d.loaded, isNot(contains('kdeconnect_mousepad')));
      expect(d.loaded, isNot(contains('kdeconnect_runcommand')));
      expect(d.loaded, isNot(contains('kdeconnect_lockdevice')));
      expect(d.autoClipboard, isFalse);
    });

    test('declining, failing and unpairing', () async {
      final d = phone(2);
      await mock.add(d);
      await client.start();
      await client.cancelPairing('phone1');
      expect(client.devices['phone1']!.pairing, Pairing.none);
      await client.requestPairing('phone1');
      await mock.pairingFailed(d, 'Timed out <b>now</b>');
      await until(() => client.devices['phone1']!.pairingError != null);
      expect(client.devices['phone1']!.pairingError, 'Timed out <b>now</b>');
      d.pairState = 3;
      await mock.changed(d);
      await until(() => client.devices['phone1']!.paired);
      await client.unpair('phone1');
      expect(client.devices['phone1']!.paired, isFalse);
      expect(client.settings.prepared, isEmpty);
    });

    test('a device paired elsewhere gets the defaults once; later choices stay', () async {
      await mock.add(phone(3));
      await client.start();
      expect(client.devices['phone1']!.loaded, isNot(contains('kdeconnect_mousepad')));
      final input = capabilities.firstWhere((c) => c.id == 'input');
      await client.setCapability('phone1', input, true);
      await client.refresh();
      expect(client.devices['phone1']!.loaded, contains('kdeconnect_mousepad'));
    });
  });

  test('switches: clipboard automation and offered commands are written for the daemon', () async {
    await mock.add(phone(3));
    await client.start();
    var told = <String>[];
    final watcher = DBusClient(address);
    final sub = DBusSignalStream(watcher, interface: 'org.kde.kdeconnect.config')
        .listen((s) => told.add(s.path.value));
    await watcher.ping();
    await client.setAutoClipboard('phone1', true);
    expect(client.devices['phone1']!.autoClipboard, isTrue);
    await client.setOurCommands('phone1', [const Command('a', 'Lock', 'loginctl lock-session')]);
    expect(client.devices['phone1']!.ourCommands.single.command, 'loginctl lock-session');
    await until(() => told.length == 2, 'configChanged');
    expect(told, [
      '/kdeconnect/phone1/kdeconnect_clipboard',
      '/kdeconnect/phone1/kdeconnect_runcommand'
    ]);
    await sub.cancel();
    await watcher.close();
  });

  test('actions reach the daemon', () async {
    final d = phone(3)
      ..players = ['P']
      ..player = 'P'
      ..notifications['3'] = MockNotification('Chat', 'Sam', 'hi', reply: true);
    await mock.add(d);
    await client.start();
    mock.calls.clear();
    await client.ring('phone1');
    await client.sendClipboard('phone1');
    await client.share('phone1', 'https://example.org/x');
    await client.share('phone1', 'just words');
    await client.media('phone1', 'PlayPause');
    await client.setPlayerVolume('phone1', 30);
    await client.reply('phone1', '3', 'on my way');
    await client.runTheirs('phone1', 'k');
    await client.dismiss('phone1', '3');
    expect(
        mock.calls,
        containsAll([
          'phone1 findmyphone.ring',
          'phone1 clipboard.sendClipboard',
          'phone1 share.shareUrl https://example.org/x',
          'phone1 share.shareText just words',
          'phone1 mprisremote.sendAction PlayPause',
          'phone1 mprisremote.set volume 30',
          'phone1 notification3.sendReply on my way',
          'phone1 remotecommands.triggerCommand k',
          'phone1 notification3.dismiss',
        ]));
    await until(() => client.devices['phone1']!.notifications.isEmpty);
    expect(await client.mount('phone1'), '/run/user/1000/phone1/storage');
  });

  test('what can’t be done says why', () async {
    final d = phone(3)..mountFails = true;
    await mock.add(d);
    await client.start();
    await expectLater(client.mount('phone1'), weldError('Permission denied'));
    await expectLater(client.sendFiles('phone1', ['${dir.path}/nothing']), weldError('No such file'));
    await expectLater(client.sendFiles('phone1', [dir.path]), weldError('Folders'));
    await expectLater(client.ring('gone'), weldError('no longer there'));
    d.reachable = false;
    await mock.changed(d);
    await until(() => !client.devices['phone1']!.reachable);
    await expectLater(client.ring('phone1'), weldError('isn’t reachable'));
    await expectLater(client.setCustomAddresses(['phone.local']), weldError('IP address'));
    await client.setCustomAddresses(['192.168.1.7']);
    expect(mock.customDevices, ['192.168.1.7']);
  });

  group('sending files', () {
    test('a disconnect part way fails the transfer', () async {
      final d = phone(3);
      await mock.add(d);
      await client.start();
      final f = File('${dir.path}/a.txt')..writeAsStringSync('hello');
      final t = await client.sendFiles('phone1', [f.path]);
      expect(t.state, TransferState.sending);
      expect(mock.calls.where((c) => c.contains('share.')), ['phone1 share.shareUrls (${f.uri})']);
      d.reachable = false;
      await mock.changed(d);
      await until(() => t.state == TransferState.failed);
      expect(t.error, contains('disconnected'));
    });

    test('so does the daemon stopping', () async {
      await mock.add(phone(3));
      await client.start();
      final f = File('${dir.path}/a.txt')..writeAsStringSync('hello');
      final t = await client.sendFiles('phone1', [f.path]);
      await mock.stop();
      await until(() => t.state == TransferState.failed);
    });

    test('done when every byte was read (the mock reads it as the daemon would)', () async {
      await mock.add(phone(3));
      await client.start();
      final f = File('${dir.path}/a.bin')..writeAsBytesSync(List.filled(4096, 1));
      final t = await client.sendFiles('phone1', [f.path]);
      // The bus says the mock's process is this one.
      final open = f.openSync()..readSync(4096);
      await until(() => t.state == TransferState.done, '${t.state}');
      open.closeSync();
      expect(t.fraction, 1);
    });
  });

  test('the daemon restarting', () async {
    mock.devices['phone1'] = phone(3);
    await mock.stop();
    await client.start();
    expect(client.state, DaemonState.notInstalled);
    await mock.start();
    await until(() => client.state == DaemonState.running && client.devices.length == 1, 'back');
    await mock.stop();
    await until(() => client.state != DaemonState.running && client.devices.isEmpty, 'gone');
    await mock.start();
    await until(() => client.devices.length == 1, 'back again');
    expect(client.devices['phone1']!.battery, 72);
  });

  test('hostile names and notifications are shown as short plain lines', () async {
    final d = MockDevice('bad1', '<b>evil</b>\n\u202Egnp.exe\u0007${'x' * 5000}', pairState: 3)
      ..notifications['1'] = MockNotification('<img src=x>', 'a\nb', '${'y' * 100000}\n\n\n\nz');
    await mock.add(d);
    await mock.add(MockDevice('bad2', '\u200B\u200B', pairState: 0));
    await client.start();
    final c = client.devices['bad1']!;
    expect(c.name.length, lessThanOrEqualTo(60));
    expect(c.name, startsWith('<b>evil</b> gnp.exe'));
    expect(c.name, isNot(contains('\u202E')));
    expect(c.notifications.single.text.length, lessThanOrEqualTo(500));
    expect(c.notifications.single.title, 'a b');
    expect(client.devices['bad2']!.name, 'Unnamed device');
  });

  group('command line', () {
    Future<(int, String, String)> run(List<String> argv) async {
      final out = StringBuffer(), err = StringBuffer();
      final c = WeldClient(
          bus: DBusClient(address),
          config: KdcConfig('${dir.path}/config'),
          settings: WeldSettings(File('${dir.path}/weld.json')),
          installed: () => true)
        ..pollEvery = const Duration(milliseconds: 20);
      final code = await runCli(argv, client: c, out: out, err: err);
      await c.close();
      return (code, '$out', '$err');
    }

    test('status', () async {
      await mock.add(phone(3));
      final (code, out, _) = await run(['status', '--json']);
      expect(code, 0);
      expect(out, contains('"daemon":"running"'));
      expect(out, contains('"battery":72'));
      await mock.stop();
      final stopped = await run(['status', '--json']);
      expect(stopped.$2, contains('"daemon":"stopped"'));
    });

    test('ring, and which device', () async {
      await mock.add(phone(3));
      expect((await run(['ring'])).$1, 0);
      expect(mock.calls, contains('phone1 findmyphone.ring'));
      await mock.add(MockDevice('tab1', 'Tab', pairState: 3));
      final two = await run(['ring']);
      expect(two.$1, 1);
      expect(two.$3, contains('--device'));
      expect((await run(['ring', '--device', 'tab'])).$1, 0);
    });

    test('usage and failures', () async {
      expect((await run(['send'])).$1, 2);
      expect((await run(['ring', '--what'])).$1, 2);
      expect((await run(['dance'])).$1, 2);
      final none = await run(['ring']);
      expect(none.$1, 1);
      expect(none.$3, contains('No paired device'));
    });
  });
}
