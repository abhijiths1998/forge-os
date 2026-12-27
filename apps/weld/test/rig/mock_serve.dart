// The mock daemon on the session bus this is started in, with a paired phone
// and a stranger asking: for trying the built app and command line.
//   dart compile exe test/rig/mock_serve.dart -o build/mock_serve
import 'dart:io';

import 'package:dbus/dbus.dart';

import '../support/mock_kdc.dart';

Future<void> main() async {
  final mock = MockKdc(DBusAddress(Platform.environment['DBUS_SESSION_BUS_ADDRESS']!));
  mock.announcedName = 'forge-desk';
  final phone = MockDevice('pixel', 'Pixel 9', pairState: 3)
    ..charge = 64
    ..charging = true
    ..players = ['Spotify']
    ..player = 'Spotify'
    ..title = 'Still Water'
    ..artist = 'The Forge'
    ..playing = true
    ..commands = {'t': {'name': 'Torch', 'command': ''}}
    ..notifications['1'] = MockNotification('Messages', 'Sam', 'Are we still on for seven?', reply: true);
  mock.devices['pixel'] = phone;
  mock.devices['tab'] = MockDevice('tab', 'Galaxy Tab', type: 'tablet', pairState: 3, reachable: false);
  await mock.start();
  ProcessSignal.sigterm.watch().listen((_) => exit(0));
}
