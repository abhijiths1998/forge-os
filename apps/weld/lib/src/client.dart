// Weld's side of org.kde.kdeconnect (checked against 26.08.3's source and its
// running daemon). The daemon does the pairing, the encryption and the
// network; this only asks it. Its objects don't send PropertiesChanged: each
// has signals of its own, and after any of them the device is read again.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dbus/dbus.dart';

import 'capabilities.dart';
import 'kconfig.dart';
import 'model.dart';
import 'progress.dart';
import 'sanitize.dart';
import 'settings.dart';

const service = 'org.kde.kdeconnect';
const _iface = 'org.kde.kdeconnect';
const _root = '/modules/kdeconnect';

enum DaemonState { unknown, notInstalled, stopped, running }

/// A refused or failed request, in words for the user.
class WeldError implements Exception {
  WeldError(this.message);
  final String message;

  @override
  String toString() => message;
}

class WeldClient {
  WeldClient(
      {DBusClient? bus, KdcConfig? config, WeldSettings? settings, this.installed = _installed, this.daemonPid})
      : bus = bus ?? DBusClient.session(),
        config = config ?? KdcConfig.fromEnvironment(),
        settings = settings ?? WeldSettings.load();

  final DBusClient bus;
  final KdcConfig config;
  final WeldSettings settings;

  /// Whether kdeconnectd is on this computer, when the bus can't say.
  final bool Function() installed;

  static bool _installed() =>
      ['/usr/bin/kdeconnectd', '/usr/lib/kdeconnectd', '/usr/local/bin/kdeconnectd'].any((p) => File(p).existsSync());

  DaemonState state = DaemonState.unknown;
  final devices = <String, Device>{};
  final transfers = <Transfer>[];
  final received = <Received>[];
  String announcedName = '';
  List<String> customAddresses = const [];

  /// The daemon's process, when the bus can't say (tests).
  final Future<int> Function()? daemonPid;

  /// How often a send's progress is read.
  Duration pollEvery = const Duration(milliseconds: 100);

  /// Called after anything above changed.
  void Function()? onChange;

  final _subscriptions = <StreamSubscription<Object?>>[];
  final _dirty = <String>{};
  Timer? _debounce;
  bool _listDirty = false;
  Future<void> _work = Future.value();
  bool _closed = false;
  final _watching = <Timer>{};

  void _changed() {
    if (!_closed) onChange?.call();
  }

  // ------------------------------------------------------------ connection

  Future<void> start() async {
    _subscriptions.add(bus.nameOwnerChanged.listen((e) {
      if (e.name != service) return;
      if (e.newOwner == null) {
        _daemonGone();
      } else {
        refresh();
      }
    }));
    _subscriptions.add(DBusSignalStream(bus, sender: service).listen(_signal));
    await refresh();
  }

  Future<void> close() async {
    _closed = true;
    _debounce?.cancel();
    for (final t in _watching) {
      t.cancel();
    }
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await bus.close();
  }

  void _daemonGone() {
    state = DaemonState.stopped;
    devices.clear();
    // A read in flight may never be answered; don't make the next one wait.
    _work = Future.value();
    for (final t in transfers.where((t) => t.state == TransferState.sending)) {
      t.state = TransferState.failed;
      t.error = 'KDE Connect stopped during the transfer';
    }
    _changed();
  }

  /// Reads everything again. Never starts the daemon by itself.
  Future<void> refresh() => _serial(() async {
        if (!await bus.nameHasOwner(service)) {
          final activatable = await bus.listActivatableNames();
          state = activatable.contains(service) || installed() ? DaemonState.stopped : DaemonState.notInstalled;
          devices.clear();
          return;
        }
        await _loadList(all: true);
        state = DaemonState.running;
      });

  /// One read at a time, and a daemon that vanishes meanwhile is no error.
  Future<void> _serial(Future<void> Function() job) {
    return _work = _work.then((_) async {
      if (_closed) return;
      try {
        await job();
      } on DBusMethodResponseException {
        // Gone between two calls; its own signal follows.
      } on DBusClosedException {
        return;
      } on WeldError {
        // It stopped answering; the next signal or refresh tries again.
      }
      _changed();
    });
  }

  Future<void> startDaemon() async {
    try {
      await bus.startServiceByName(service);
    } catch (_) {
      // Installed, but without its D-Bus service file.
      try {
        await Process.start('kdeconnectd', const [], mode: ProcessStartMode.detached);
      } on ProcessException {
        throw WeldError('KDE Connect didn’t start. Is the kdeconnect package installed?');
      }
    }
    for (var i = 0; i < 50 && !await bus.nameHasOwner(service); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await refresh();
    if (state != DaemonState.running) throw WeldError('KDE Connect didn’t start.');
  }

  void _signal(DBusSignal s) {
    final parts = s.path.value.split('/');
    // /modules/kdeconnect[/devices/<id>[/<plugin>…]]
    if (!s.path.value.startsWith(_root)) return;
    if (parts.length < 5) {
      _listDirty = true;
    } else {
      final id = parts[4];
      final d = devices[id];
      final text = s.values.isNotEmpty && s.values.first is DBusString ? s.values.first.asString() : null;
      if (s.name == 'pairingFailed' && d != null) {
        d.pairingError = clean(text, max: 200);
      } else if (s.name == 'shareReceived' && text != null && d != null) {
        _received(d, text);
      }
      _dirty.add(id);
    }
    _debounce ??= Timer(const Duration(milliseconds: 60), () {
      _debounce = null;
      final list = _listDirty;
      final ids = {..._dirty};
      _listDirty = false;
      _dirty.clear();
      _serial(() async {
        if (state != DaemonState.running) return;
        if (list) await _loadList(all: true);
        if (!list) {
          await Future.wait([
            for (final d in devices.values.toList())
              if (ids.contains(d.id)) _load(d)
          ]);
        }
      });
    });
  }

  void _received(Device d, String url) {
    final uri = Uri.tryParse(url);
    var label = url;
    if (uri != null && uri.isScheme('file')) {
      try {
        label = uri.pathSegments.last;
      } catch (_) {}
    }
    received.insert(0, Received(d.id, url, clean(label, max: 100)));
    if (received.length > 20) received.removeLast();
  }

  // ------------------------------------------------------------ reading

  Future<List<DBusValue>> _call(String path, String interface, String method, [List<DBusValue> args = const []]) async {
    final r = await bus
        .callMethod(
            destination: service,
            path: DBusObjectPath(path),
            interface: interface,
            name: method,
            values: args,
            noAutoStart: true)
        .timeout(const Duration(seconds: 25), onTimeout: () => throw WeldError('KDE Connect isn’t answering.'));
    return r.returnValues;
  }

  Future<Map<String, DBusValue>> _props(String path, String interface) async {
    try {
      final r = await _call(path, 'org.freedesktop.DBus.Properties', 'GetAll', [DBusString(interface)]);
      return r.first.asStringVariantDict();
    } on DBusMethodResponseException {
      return const {};
    }
  }

  static String _string(Map<String, DBusValue> m, String k) => m[k] is DBusString ? m[k]!.asString() : '';
  static bool _bool(Map<String, DBusValue> m, String k) => m[k] is DBusBoolean && m[k]!.asBoolean();
  static int _int(Map<String, DBusValue> m, String k) => m[k] is DBusInt32 ? m[k]!.asInt32() : 0;
  static List<String> _strings(Map<String, DBusValue> m, String k) =>
      m[k] is DBusArray ? m[k]!.asStringArray().toList() : const [];
  static String _bytes(Map<String, DBusValue> m, String k) {
    if (m[k] is! DBusArray) return '';
    final b = m[k]!.asByteArray().toList();
    return b.length > 200000 ? '' : utf8.decode(b, allowMalformed: true);
  }

  /// The daemon's devices; new ones join only once they have been read.
  Future<void> _loadList({required bool all}) async {
    final ids = (await _call(_root, '$_iface.daemon', 'devices', const [DBusBoolean(false), DBusBoolean(false)]))
        .first
        .asStringArray()
        .where(validId)
        .take(64)
        .toSet();
    devices.removeWhere((id, _) => !ids.contains(id));
    final name = await _call(_root, '$_iface.daemon', 'announcedName');
    announcedName = clean(name.first.asString(), max: 60);
    await Future.wait([
      for (final id in ids)
        if (devices[id] case final d?)
          if (all) _load(d) else Future<void>.value()
        else
          _add(Device(id)),
    ]);
    final custom = await _props(_root, '$_iface.daemon');
    customAddresses = [for (final a in _strings(custom, 'customDevices')) clean(a, max: 64)];
  }

  Future<void> _add(Device d) async {
    if (await _load(d)) devices[d.id] = d;
  }

  /// False when the device is gone.
  Future<bool> _load(Device d) async {
    final path = '$_root/devices/${d.id}';
    final p = await _props(path, '$_iface.device');
    if (p.isEmpty) {
      devices.remove(d.id);
      return false;
    }
    d.name = clean(_string(p, 'name'), max: 60);
    if (d.name.isEmpty) d.name = 'Unnamed device';
    d.type = _string(p, 'type');
    d.reachable = _bool(p, 'isReachable');
    d.pairing = Pairing.values[_int(p, 'pairState').clamp(0, 3)];
    final pairing = d.pairing == Pairing.requested || d.pairing == Pairing.requestedByPeer;
    d.key = pairing ? clean(_string(p, 'verificationKey'), max: 16) : '';
    if (d.paired) d.pairingError = null;
    d.addresses = [for (final a in _strings(p, 'reachableAddresses')) clean(a, max: 64)];
    d.supported = _strings(p, 'supportedPlugins').toSet();

    // Paired by some other way (KDE's own notification): the same safe start.
    if (d.paired && !settings.prepared.contains(d.id)) await _safeDefaults(d);
    if (d.pairing == Pairing.none && settings.prepared.contains(d.id)) settings.setPrepared(d.id, false);

    final loaded = await _call(path, '$_iface.device', 'loadedPlugins');
    d.loaded = loaded.first.asStringArray().toSet();
    final enabled = <String>{};
    if (d.paired) {
      await Future.wait([
        for (final plugin in {for (final c in capabilities) ...c.plugins}.where(d.supported.contains))
          _call(path, '$_iface.device', 'isPluginEnabled', [DBusString(plugin)])
              .then((r) => r.first.asBoolean() ? enabled.add(plugin) : false),
      ]);
    }
    d.enabled = enabled;
    d.autoClipboard = d.paired && config.autoClipboard(d.id);
    d.ourCommands = d.paired ? config.commands(d.id) : const [];

    d.battery = null;
    d.charging = false;
    if (d.has('kdeconnect_battery')) {
      final b = await _props('$path/battery', '$_iface.device.battery');
      final charge = b['charge'] is DBusInt32 ? b['charge']!.asInt32() : -1;
      if (charge >= 0 && charge <= 100) d.battery = charge;
      d.charging = _bool(b, 'isCharging');
    }
    d.notifications = d.has('kdeconnect_notifications') ? await _notifications(path) : const [];
    d.playing = d.has('kdeconnect_mprisremote') ? await _playing(path) : null;
    d.sinks = d.has('kdeconnect_remotesystemvolume') ? await _sinks(path) : const [];
    d.theirCommands = d.has('kdeconnect_remotecommands')
        ? parseCommands(_bytes(await _props('$path/remotecommands', '$_iface.device.remotecommands'), 'commands'),
            (n) => clean(n, max: 80))
        : const [];
    d.mounted = false;
    d.mountError = null;
    if (d.has('kdeconnect_sftp')) {
      try {
        d.mounted = (await _call('$path/sftp', '$_iface.device.sftp', 'isMounted')).first.asBoolean();
        final e = (await _call('$path/sftp', '$_iface.device.sftp', 'getMountError')).first.asString();
        if (!d.mounted && e.isNotEmpty) d.mountError = clean(e, max: 200);
      } on DBusMethodResponseException {
        // The plugin went away.
      }
    }
    // A transfer can't outlive the link.
    if (!d.reachable) {
      for (final t in transfers.where((t) => t.deviceId == d.id && t.state == TransferState.sending)) {
        t.state = TransferState.failed;
        t.error = 'The device disconnected during the transfer';
      }
    }
    return true;
  }

  Future<List<PhoneNotification>> _notifications(String path) async {
    try {
      final ids = (await _call('$path/notifications', '$_iface.device.notifications', 'activeNotifications'))
          .first
          .asStringArray()
          .where(validId)
          .toList()
        ..sort((a, b) => (int.tryParse(b) ?? 0).compareTo(int.tryParse(a) ?? 0));
      final all = await Future.wait(ids.take(30).map((id) async {
        final p = await _props('$path/notifications/$id', '$_iface.device.notifications.notification');
        if (p.isEmpty) return null;
        final title = clean(_string(p, 'title'));
        final text = clean(_string(p, 'text'), max: 500, lines: true);
        return PhoneNotification(
          id: id,
          app: clean(_string(p, 'appName'), max: 60),
          title: title,
          text: title.isEmpty && text.isEmpty ? clean(_string(p, 'ticker'), max: 500) : text,
          dismissable: _bool(p, 'dismissable'),
          replyable: _string(p, 'replyId').isNotEmpty,
        );
      }));
      return all.nonNulls.toList();
    } on DBusMethodResponseException {
      return const [];
    }
  }

  Future<NowPlaying?> _playing(String path) async {
    final m = await _props('$path/mprisremote', '$_iface.device.mprisremote');
    final players = _strings(m, 'playerList').take(16).toList();
    if (players.isEmpty) return null;
    return NowPlaying(
      players: players,
      player: _string(m, 'player'),
      title: clean(_string(m, 'title')),
      artist: clean(_string(m, 'artist')),
      playing: _bool(m, 'isPlaying'),
      volume: _int(m, 'volume').clamp(0, 100),
    );
  }

  Future<List<Sink>> _sinks(String path) async {
    final p = await _props('$path/remotesystemvolume', '$_iface.device.remotesystemvolume');
    try {
      final list = jsonDecode(_bytes(p, 'sinks')) as List<dynamic>;
      return [
        for (final s in list.take(8))
          if (s is Map && s['name'] is String)
            Sink(
              name: s['name'] as String,
              label: clean(s['description'] ?? s['name'], max: 60),
              volume: (s['volume'] as num? ?? 0).toInt(),
              max: max(1, (s['maxVolume'] as num? ?? 65536).toInt()),
              muted: s['muted'] == true,
            )
      ];
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------ asking

  Device _device(String id) => devices[id] ?? (throw WeldError('That device is no longer there.'));

  Device _ready(String id, [String? plugin, String? what]) {
    final d = _device(id);
    if (!d.paired) throw WeldError('${d.name} isn’t paired.');
    if (!d.reachable) throw WeldError('${d.name} isn’t reachable right now.');
    if (plugin != null && !d.has(plugin)) throw WeldError('$what is off for ${d.name}, or it can’t do that.');
    return d;
  }

  /// A request the user made: failures come back as [WeldError].
  Future<List<DBusValue>> _ask(String id, String? plugin, String method, [List<DBusValue> args = const []]) async {
    final sub = plugin == null ? '' : '/$plugin';
    final iface = plugin == null ? '$_iface.device' : '$_iface.device.$plugin';
    try {
      return await _call('$_root/devices/$id$sub', iface, method, args);
    } on DBusMethodResponseException catch (e) {
      throw WeldError('KDE Connect refused: ${clean(e.response.values.firstOrNull?.toNative().toString() ?? e.errorName)}');
    }
  }

  Future<void> _reload(String id) => _serial(() async {
        final d = devices[id];
        if (d != null) await _load(d);
      });

  // --- pairing: never without the user's click

  Future<void> _safeDefaults(Device d) async {
    final path = '$_root/devices/${d.id}';
    for (final c in capabilities.where((c) => c.safeOff)) {
      for (final plugin in c.plugins.where(d.supported.contains)) {
        await _call(path, '$_iface.device', 'setPluginEnabled', [DBusString(plugin), const DBusBoolean(false)]);
      }
    }
    config.setAutoClipboard(d.id, false);
    await _configChanged(d.id, 'kdeconnect_clipboard');
    settings.setPrepared(d.id, true);
  }

  Future<void> requestPairing(String id) async {
    final d = _device(id)..pairingError = null;
    await _safeDefaults(d);
    await _ask(id, null, 'requestPairing');
    await _reload(id);
  }

  Future<void> acceptPairing(String id) async {
    await _safeDefaults(_device(id));
    await _ask(id, null, 'acceptPairing');
    await _reload(id);
  }

  /// Declines a request, or takes back ours.
  Future<void> cancelPairing(String id) async {
    await _ask(id, null, 'cancelPairing');
    await _reload(id);
  }

  Future<void> unpair(String id) async {
    await _ask(id, null, 'unpair');
    settings.setPrepared(id, false);
    await refresh();
  }

  // --- what each device may do

  Future<void> setCapability(String id, Capability c, bool on) async {
    final d = _device(id);
    for (final plugin in c.plugins.where(d.supported.contains)) {
      await _ask(id, null, 'setPluginEnabled', [DBusString(plugin), DBusBoolean(on)]);
    }
    await _reload(id);
  }

  Future<void> _configChanged(String id, String plugin) => bus.emitSignal(
      path: DBusObjectPath('/kdeconnect/$id/$plugin'), interface: '$_iface.config', name: 'configChanged');

  Future<void> setAutoClipboard(String id, bool on) async {
    _device(id);
    config.setAutoClipboard(id, on);
    await _configChanged(id, 'kdeconnect_clipboard');
    await _reload(id);
  }

  Future<void> setOurCommands(String id, List<Command> commands) async {
    _device(id);
    config.setCommands(id, commands);
    await _configChanged(id, 'kdeconnect_runcommand');
    await _reload(id);
  }

  // --- doing things

  Future<void> ring(String id) async {
    _ready(id, 'kdeconnect_findmyphone', 'Ringing');
    await _ask(id, 'findmyphone', 'ring');
  }

  Future<void> sendClipboard(String id) async {
    _ready(id, 'kdeconnect_clipboard', 'The clipboard');
    // The daemon reads the clipboard itself: its D-Bus takes no text.
    await _ask(id, 'clipboard', 'sendClipboard');
  }

  /// A web address is shared as a link, anything else as text.
  Future<void> share(String id, String text) async {
    _ready(id, 'kdeconnect_share', 'Sharing');
    final t = text.trim();
    if (t.isEmpty) return;
    final link = RegExp(r'^https?://\S+$').hasMatch(t);
    await _ask(id, 'share', link ? 'shareUrl' : 'shareText', [DBusString(t)]);
  }

  Future<Transfer> sendFiles(String id, List<String> paths) async {
    _ready(id, 'kdeconnect_share', 'Sharing');
    final files = <File>[];
    var total = 0;
    for (final p in paths) {
      final f = File(p).absolute;
      final stat = f.statSync();
      if (stat.type == FileSystemEntityType.directory) {
        throw WeldError('Folders can’t be sent: pick the files in it.');
      }
      if (stat.type != FileSystemEntityType.file) throw WeldError('No such file: ${clean(p, max: 200)}');
      files.add(f);
      total += stat.size;
    }
    if (files.isEmpty) throw WeldError('Nothing to send.');
    final transfer = Transfer(id, [for (final f in files) clean(f.uri.pathSegments.last, max: 100)], total);
    transfers.insert(0, transfer);
    if (transfers.length > 20) transfers.removeLast();
    _changed();
    UploadProgress? progress;
    try {
      final pid = await (daemonPid?.call() ?? bus.getConnectionUnixProcessId(service));
      progress = UploadProgress(pid, [for (final f in files) (f.resolveSymbolicLinksSync(), f.lengthSync())]);
    } catch (_) {
      // No progress to show then.
    }
    try {
      await _ask(id, 'share', 'shareUrls', [DBusArray.string([for (final f in files) f.uri.toString()])]);
    } on WeldError catch (e) {
      transfer.state = TransferState.failed;
      transfer.error = e.message;
      _changed();
      rethrow;
    }
    _watch(transfer, progress);
    return transfer;
  }

  /// Follows [t] until it is over: done when the daemon was seen to read it
  /// all, else only "handed to it".
  void _watch(Transfer t, UploadProgress? progress) {
    var quiet = 0;
    late final Timer timer;
    void stop(TransferState state) {
      if (t.state == TransferState.sending) t.state = state;
      timer.cancel();
      _watching.remove(timer);
      _changed();
    }

    timer = Timer.periodic(pollEvery, (_) {
      if (t.state != TransferState.sending) return stop(t.state);
      if (progress == null || t.total == 0) return stop(TransferState.handedOff);
      final before = progress.sent;
      progress.poll();
      t.sent = progress.sent;
      quiet = progress.open || progress.sent != before ? 0 : quiet + 1;
      if (progress.sent >= progress.total) return stop(TransferState.done);
      // Files closed early, or never seen open.
      if (!progress.open && progress.nearlyAll && quiet >= 2) {
        t.sent = t.total;
        return stop(TransferState.done);
      }
      // Never "failed" from this alone: the last of a fast upload can go
      // between two looks. Failure comes from the link or the daemon going.
      // The daemon gives a receiver 30 s to fetch a file, so before the first
      // and between two, silence means little.
      final between = progress.seen ? progress.fileDone : t.total >= 1 << 20;
      if (quiet * pollEvery.inMilliseconds >= (between ? 35000 : 5000)) return stop(TransferState.handedOff);
      if (t.sent != before) _changed();
    });
    _watching.add(timer);
  }

  Future<void> dismiss(String id, String notification) async {
    _ready(id, 'kdeconnect_notifications', 'Notifications');
    await _call('$_root/devices/$id/notifications/$notification', '$_iface.device.notifications.notification',
        'dismiss');
    await _reload(id);
  }

  Future<void> reply(String id, String notification, String message) async {
    _ready(id, 'kdeconnect_notifications', 'Notifications');
    if (message.trim().isEmpty) return;
    await _call('$_root/devices/$id/notifications/$notification', '$_iface.device.notifications.notification',
        'sendReply', [DBusString(message)]);
  }

  /// "PlayPause", "Next" or "Previous".
  Future<void> media(String id, String action) async {
    _ready(id, 'kdeconnect_mprisremote', 'Now playing');
    await _ask(id, 'mprisremote', 'sendAction', [DBusString(action)]);
  }

  /// Asks the device which players it has.
  Future<void> askPlayers(String id) async {
    final d = devices[id];
    if (d == null || !d.reachable || !d.has('kdeconnect_mprisremote')) return;
    try {
      await _ask(id, 'mprisremote', 'requestPlayerList');
    } on WeldError {
      // Nothing to show then.
    }
  }

  Future<void> _setMedia(String id, String property, DBusValue value) async {
    _ready(id, 'kdeconnect_mprisremote', 'Now playing');
    await _call('$_root/devices/$id/mprisremote', 'org.freedesktop.DBus.Properties', 'Set',
        [DBusString('$_iface.device.mprisremote'), DBusString(property), DBusVariant(value)]);
  }

  Future<void> setPlayer(String id, String player) => _setMedia(id, 'player', DBusString(player));
  Future<void> setPlayerVolume(String id, int volume) => _setMedia(id, 'volume', DBusInt32(volume));

  Future<void> setSinkVolume(String id, String sink, int volume) async {
    _ready(id, 'kdeconnect_remotesystemvolume', 'Volume');
    await _ask(id, 'remotesystemvolume', 'sendVolume', [DBusString(sink), DBusInt32(volume)]);
  }

  Future<void> runTheirs(String id, String key) async {
    _ready(id, 'kdeconnect_remotecommands', 'Its commands');
    await _ask(id, 'remotecommands', 'triggerCommand', [DBusString(key)]);
  }

  /// Mounts the device's files (sshfs) and returns where.
  Future<String> mount(String id, {Duration patience = const Duration(seconds: 15)}) async {
    _ready(id, 'kdeconnect_sftp', 'Browsing files');
    await _ask(id, 'sftp', 'mount');
    for (var waited = Duration.zero; waited < patience; waited += const Duration(milliseconds: 200)) {
      if ((await _ask(id, 'sftp', 'isMounted')).first.asBoolean()) {
        await _reload(id);
        final root = (await _ask(id, 'sftp', 'mountPoint')).first.asString();
        // Android offers some folders only; the first is the one to open.
        final dirs = (await _ask(id, 'sftp', 'getDirectories')).first.asStringVariantDict();
        final inside = dirs.keys.where((k) => k.startsWith(root)).toList()..sort();
        return inside.isEmpty ? root : inside.first;
      }
      final error = (await _ask(id, 'sftp', 'getMountError')).first.asString();
      if (error.isNotEmpty) throw WeldError(clean(error, max: 200));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    throw WeldError('The device didn’t offer its files. Allow file access in KDE Connect on the device.');
  }

  Future<void> unmount(String id) async {
    await _ask(id, 'sftp', 'unmount');
    await _reload(id);
  }

  // --- this computer

  Future<void> setAnnouncedName(String name) async {
    final n = clean(name, max: 32);
    if (n.isEmpty) return;
    await _call(_root, '$_iface.daemon', 'setAnnouncedName', [DBusString(n)]);
    await refresh();
  }

  /// Addresses to try directly, for networks that drop the announcements.
  Future<void> setCustomAddresses(List<String> addresses) async {
    for (final a in addresses) {
      if (InternetAddress.tryParse(a) == null) throw WeldError('That isn’t an IP address.');
    }
    await _call(_root, 'org.freedesktop.DBus.Properties', 'Set', [
      const DBusString('$_iface.daemon'),
      const DBusString('customDevices'),
      DBusVariant(DBusArray.string(addresses)),
    ]);
    await refresh();
  }

  /// Announce again and look again.
  Future<void> search() async {
    if (state == DaemonState.running) await _call(_root, '$_iface.daemon', 'forceOnNetworkChange');
    await refresh();
  }
}
