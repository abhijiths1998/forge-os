// Weld's client against two real kdeconnectd (run by pair.sh): pairing both
// ways, the safe defaults, commands, files with progress, and a peer that dies.
//
//   dart compile exe test/rig/real_check.dart -o build/real_check
//   test/rig/pair.sh PKG DEPS WORK build/real_check
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:weld/src/capabilities.dart';
import 'package:weld/src/client.dart';
import 'package:weld/src/kconfig.dart';
import 'package:weld/src/model.dart';
import 'package:weld/src/settings.dart';

var failures = 0;

void check(String what, bool ok, [Object? detail]) {
  stdout.writeln('${ok ? 'ok  ' : 'FAIL'} $what${detail == null ? '' : '  ($detail)'}');
  if (!ok) failures++;
}

Future<bool> until(bool Function() done, [int seconds = 20]) async {
  for (var i = 0; i < seconds * 20 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  return done();
}

Future<void> main() async {
  final env = Platform.environment;
  WeldClient client(String n) {
    final home = env['${n}_HOME']!;
    return WeldClient(
        bus: DBusClient(DBusAddress(env['${n}_BUS']!)),
        config: KdcConfig('$home/.config'),
        settings: WeldSettings(File('$home/.config/weld/settings.json')),
        installed: () => true);
  }

  final a = client('A'), b = client('B');
  await a.start();
  await b.start();
  check('both daemons running', a.state == DaemonState.running && b.state == DaemonState.running);
  check('they see each other', await until(() => a.devices.length == 1 && b.devices.length == 1),
      '${a.devices.length}/${b.devices.length}');
  final bid = a.devices.keys.first, aid = b.devices.keys.first;
  Device B() => a.devices[bid]!;
  Device A() => b.devices[aid]!;
  check('names', B().name == 'Rig-B' && A().name == 'Rig-A', '${B().name}, ${A().name}');
  check('addresses', B().addresses.contains('10.77.0.2'), B().addresses);

  // Ask and be refused.
  await a.requestPairing(bid);
  check('request reaches the peer', await until(() => A().pairing == Pairing.requestedByPeer));
  check('same verification key', B().key.isNotEmpty && B().key == A().key, '${B().key} ${A().key}');
  await b.cancelPairing(aid);
  check('declined', await until(() => B().pairing == Pairing.none), B().pairingError);

  // Ask and be accepted.
  await a.requestPairing(bid);
  await until(() => A().pairing == Pairing.requestedByPeer);
  await b.acceptPairing(aid);
  // With the plugin's libraries installed, remote input is offered at all.
  check('paired', await until(() => B().paired && A().paired && B().loaded.isNotEmpty && A().loaded.isNotEmpty));
  for (final (name, d) in [('A', A()), ('B', B())]) {
    final risky = d.loaded.intersection({
      for (final c in capabilities.where((c) => c.safeOff)) ...c.plugins,
    });
    check('$name: nothing risky loaded', risky.isEmpty, risky);
    check('$name: clipboard not automatic', !d.autoClipboard);
  }
  check('daemon agrees autoShare is off', await _prop(env['A_BUS']!, bid, 'clipboard', 'isAutoShareDisabled') == true);

  // A command B offers, run by A, only once B allows it.
  await b.setOurCommands(aid, [Command('k1', 'Café "one"; two, \\three', 'touch ${env['B_HOME']}/ran')]);
  check('command list not offered while off', B().theirCommands.isEmpty, B().theirCommands.length);
  await b.setCapability(aid, capabilities.firstWhere((c) => c.id == 'commands'), true);
  check('offered once on', await until(() => B().theirCommands.length == 1), B().theirCommands.length);
  if (B().theirCommands.isNotEmpty) {
    check('the name survives', B().theirCommands.first.name == 'Café "one"; two, \\three', B().theirCommands.first.name);
    check('and reads back here', A().ourCommands.single.command == 'touch ${env['B_HOME']}/ran');
    await a.runTheirs(bid, 'k1');
    check('command ran', await until(() => File('${env['B_HOME']}/ran').existsSync(), 8));
  }

  // The built command line, against the same daemon.
  final cli = env['WELD_CLI'];
  if (cli != null) {
    Future<ProcessResult> weld(List<String> args) => Process.run(cli, args, environment: {
          'DBUS_SESSION_BUS_ADDRESS': env['A_BUS']!,
          'HOME': env['A_HOME']!,
          'XDG_CONFIG_HOME': '${env['A_HOME']}/.config',
        });
    final status = await weld(['status', '--json']);
    check('weld status', status.exitCode == 0 && '${status.stdout}'.contains('"name":"Rig-B"'), status.stdout);
    File('${env['A_HOME']}/cli.txt').writeAsStringSync('from the command line');
    final sent = await weld(['send', '${env['A_HOME']}/cli.txt']);
    check('weld send', sent.exitCode == 0, '${sent.stderr}'.trim());
    check('arrives', await until(() => File('${env['B_HOME']}/Downloads/cli.txt').existsSync()));
    final ring = await weld(['ring']);
    check('weld ring', ring.exitCode == 0, '${ring.stderr}'.trim());
    final clip = await weld(['clipboard']);
    check('weld clipboard', clip.exitCode == 0, '${clip.stderr}'.trim());
  }

  // Files.
  final dir = Directory('${env['A_HOME']}/send')..createSync();
  final odd = File('${dir.path}/na me#1%.txt')..writeAsStringSync('hi');
  File('${env['B_HOME']}/Downloads/na me#1%.txt').writeAsStringSync('older');
  final big = File('${dir.path}/big.bin');
  final raf = big.openSync(mode: FileMode.write);
  raf.truncateSync(100 * 1024 * 1024);
  raf.closeSync();
  final seen = <int>{};
  final watch = Stopwatch()..start();
  a.onChange = () {
    if (a.transfers.isNotEmpty && seen.add(a.transfers.first.sent) && env['WELD_RIG_TRACE'] != null) {
      stdout.writeln('     ${watch.elapsedMilliseconds} ms ${a.transfers.first.sent} ${a.transfers.first.state.name}');
    }
  };
  final t = await a.sendFiles(bid, [odd.path, big.path]);
  final clock = Stopwatch()..start();
  await until(() => t.state != TransferState.sending, 90);
  stdout.writeln('     sent ${t.sent} of ${t.total} in ${clock.elapsed.inSeconds} s');
  check('transfer done', t.state == TransferState.done, '${t.state} ${t.error}');
  check('progress reported', seen.length > 2, '${seen.length} steps of ${t.total}');
  final got = File('${env['B_HOME']}/Downloads/big.bin');
  check('received whole', await until(() => got.existsSync() && got.lengthSync() == big.lengthSync()));
  check('nothing overwritten', File('${env['B_HOME']}/Downloads/na me#1%.txt').readAsStringSync() == 'older');
  check('received listed', await until(() => b.received.isNotEmpty), b.received.map((r) => r.label).toList());

  // A second send: the progress name is taken again.
  final t2 = await a.sendFiles(bid, [odd.path]);
  await until(() => t2.state != TransferState.sending);
  check('second transfer over', t2.state != TransferState.sending && t2.state != TransferState.failed, '${t2.state} ${t2.error}');

  await a.ring(bid);
  await a.sendClipboard(bid);
  await a.share(bid, 'some text');
  check('ring, clipboard, text accepted', true);

  // The peer dies in the middle of a transfer.
  big.openSync(mode: FileMode.append)
    ..truncateSync(4000 * 1024 * 1024)
    ..closeSync();
  final t3 = await a.sendFiles(bid, [big.path]);
  await until(() => t3.sent > 0);
  final pid = await b.bus.getConnectionUnixProcessId('org.kde.kdeconnect');
  Process.killPid(pid, ProcessSignal.sigkill);
  check('peer noticed gone', await until(() => b.state == DaemonState.stopped), b.state);
  check('offline, still paired', await until(() => !B().reachable && B().paired, 40), '${B().reachable} ${B().pairing}');
  check('transfer marked failed', await until(() => t3.state == TransferState.failed), '${t3.state} ${t3.error}');

  await a.unpair(bid);
  check('unpaired', await until(() => !(a.devices[bid]?.paired ?? false)));

  // Our own daemon stops.
  Process.killPid(await a.bus.getConnectionUnixProcessId('org.kde.kdeconnect'));
  check('own daemon stop noticed', await until(() => a.state == DaemonState.stopped && a.devices.isEmpty));

  await a.close();
  await b.close();
  stdout.writeln(failures == 0 ? 'ALL OK' : '$failures FAILED');
  exit(failures == 0 ? 0 : 1);
}

Future<Object?> _prop(String address, String id, String plugin, String name) async {
  final bus = DBusClient(DBusAddress(address));
  final r = await bus.callMethod(
      destination: 'org.kde.kdeconnect',
      path: DBusObjectPath('/modules/kdeconnect/devices/$id/$plugin'),
      interface: 'org.freedesktop.DBus.Properties',
      name: 'Get',
      values: [DBusString('org.kde.kdeconnect.device.$plugin'), DBusString(name)]);
  await bus.close();
  return r.returnValues.first.asVariant().toNative();
}
