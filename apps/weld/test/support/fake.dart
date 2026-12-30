// A client whose state the test sets, for the window: no bus, no daemon.
import 'package:forge_ui/forge_ui.dart';
import 'package:weld/src/capabilities.dart';
import 'package:weld/src/client.dart';
import 'package:weld/src/health.dart';
import 'package:weld/src/kconfig.dart';
import 'package:weld/src/model.dart';
import 'package:weld/src/settings.dart';
import 'dart:io';

import 'package:weld/ui/app.dart';
import 'package:weld/ui/platform.dart';

import 'mock_kdc.dart' show allPlugins;

class FakeClient extends WeldClient {
  FakeClient()
      : super(config: KdcConfig('/nonexistent'), settings: WeldSettings(File('/nonexistent/weld')), installed: () => true) {
    state = DaemonState.running;
    announcedName = 'forge-desk';
  }

  final did = <String>[];
  Object? refuse;

  Future<void> _do(String what) async {
    if (refuse != null) throw WeldError('$refuse');
    did.add(what);
  }

  void add(Device d) {
    devices[d.id] = d;
    onChange?.call();
  }

  @override
  Future<void> start() async => onChange?.call();
  @override
  Future<void> refresh() => _do('refresh');
  @override
  Future<void> search() => _do('search');
  @override
  Future<void> startDaemon() => _do('startDaemon');
  @override
  Future<void> askPlayers(String id) async {}
  @override
  Future<void> requestPairing(String id) => _do('pair $id');
  @override
  Future<void> acceptPairing(String id) => _do('accept $id');
  @override
  Future<void> cancelPairing(String id) => _do('cancel $id');
  @override
  Future<void> unpair(String id) => _do('unpair $id');
  @override
  Future<void> ring(String id) => _do('ring $id');
  @override
  Future<void> sendClipboard(String id) => _do('clipboard $id');
  @override
  Future<void> share(String id, String text) => _do('share $id $text');
  @override
  Future<Transfer> sendFiles(String id, List<String> paths) async {
    await _do('send $id ${paths.join(',')}');
    return Transfer(id, paths, 1);
  }

  @override
  Future<void> dismiss(String id, String n) => _do('dismiss $n');
  @override
  Future<void> reply(String id, String n, String message) => _do('reply $n $message');
  @override
  Future<void> media(String id, String action) => _do('media $action');
  @override
  Future<void> setCapability(String id, Capability c, bool on) => _do('cap ${c.id} $on');
  @override
  Future<void> setAutoClipboard(String id, bool on) => _do('auto $on');
  @override
  Future<void> setOurCommands(String id, List<Command> commands) =>
      _do('commands ${commands.map((c) => c.command).join(';')}');
  @override
  Future<void> setCustomAddresses(List<String> addresses) => _do('addresses ${addresses.join(',')}');
}

class FakeDesktop extends Desktop {
  final picked = <String>['/home/me/holiday.jpg'];
  final opened = <String>[];
  int allowed = 0;

  @override
  Future<bool> allowPhones() async {
    allowed++;
    return true;
  }

  @override
  Future<List<String>> pickFiles() async => picked;
  @override
  Future<bool> open(String path) async {
    opened.add(path);
    return true;
  }
}

/// A device as the client would hold it.
Device device(String id, String name,
    {Pairing pairing = Pairing.paired, bool reachable = true, String type = 'phone', Set<String>? off}) {
  final closed = off ??
      {
        for (final c in capabilities.where((c) => c.safeOff)) ...c.plugins,
      };
  final d = Device(id)
    ..name = name
    ..type = type
    ..pairing = pairing
    ..reachable = reachable
    ..supported = allPlugins.toSet();
  if (pairing == Pairing.paired) {
    d.enabled = d.supported.difference(closed);
    if (reachable) d.loaded = d.enabled;
  }
  if (pairing == Pairing.requested || pairing == Pairing.requestedByPeer) d.key = '7F3A9C2E';
  return d;
}

/// The phone with everything going on.
Device busyPhone() => device('pixel', 'Pixel 9')
  ..battery = 64
  ..charging = true
  ..notifications = const [
    PhoneNotification(
        id: '2', app: 'Messages', title: 'Sam', text: 'Are we still on for seven?', dismissable: true, replyable: true),
    PhoneNotification(
        id: '1', app: 'Calendar', title: 'Dentist', text: 'Tomorrow, 09:30', dismissable: true, replyable: false),
  ]
  ..playing = const NowPlaying(
      players: ['Spotify'], player: 'Spotify', title: 'Still Water', artist: 'The Forge', playing: true, volume: 60)
  ..theirCommands = const [Command('a', 'Torch', ''), Command('b', 'Silent mode', '')];

WeldApp weld(FakeClient client, {required bool dark, Health? health, FakeDesktop? desktop}) => WeldApp(
    client: client,
    desktop: desktop ?? FakeDesktop(),
    health: () async => health ?? const Health(addresses: ['192.168.1.14']),
    palette: ForgePalette.of(dark ? forgeGlass : forgeGlass.copyWith(dark: false, accent: builtInThemes[1].accent)));
