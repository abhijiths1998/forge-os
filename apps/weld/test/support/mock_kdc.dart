// A stand-in for kdeconnectd on a private bus, with the names, paths, methods,
// properties and signals of 26.08.3 (checked against the running daemon, see
// test/rig). Tests move its devices about by hand.
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';

/// Where a test's bus socket goes: socket paths must be short, so not under
/// the build's own TMPDIR.
Directory socketDir() {
  final run = Platform.environment['XDG_RUNTIME_DIR'];
  return (run != null && Directory(run).existsSync() ? Directory(run) : Directory.systemTemp).createTempSync('weld');
}

const _service = 'org.kde.kdeconnect';
const _root = '/modules/kdeconnect';
const _device = 'org.kde.kdeconnect.device';

const allPlugins = [
  'kdeconnect_battery', 'kdeconnect_notifications', 'kdeconnect_share', 'kdeconnect_clipboard',
  'kdeconnect_findmyphone', 'kdeconnect_findthisdevice', 'kdeconnect_sftp', 'kdeconnect_mprisremote',
  'kdeconnect_remotesystemvolume', 'kdeconnect_mpriscontrol', 'kdeconnect_systemvolume',
  'kdeconnect_remotecommands', 'kdeconnect_mousepad', 'kdeconnect_presenter', 'kdeconnect_shareinputdevicesremote',
  'kdeconnect_runcommand', 'kdeconnect_lockdevice', 'kdeconnect_virtualmonitor',
];

class MockNotification {
  MockNotification(this.app, this.title, this.text, {this.reply = false, this.dismissable = true});
  final String app, title, text;
  final bool reply, dismissable;
}

class MockDevice {
  MockDevice(this.id, this.name,
      {this.type = 'phone', this.reachable = true, this.pairState = 0, List<String>? supported})
      : supported = supported ?? [...allPlugins];

  final String id;
  String name;
  String type;
  bool reachable;

  /// 0 none, 1 we asked, 2 it asked, 3 paired.
  int pairState;
  String key = '1A2B3C4D';
  final List<String> supported;

  /// Explicit switches; everything else is on, as in the real plugins.
  final enabled = <String, bool>{};
  bool isEnabled(String p) => enabled[p] ?? true;

  int charge = 72;
  bool charging = false;
  final notifications = <String, MockNotification>{};
  List<String> players = [];
  String player = '';
  String title = '', artist = '';
  bool playing = false;
  int volume = 50;
  List<Map<String, Object>> sinks = [];
  Map<String, Map<String, String>> commands = {};
  bool mounted = false;
  String mountError = '';
  bool mountFails = false;

  List<String> get loaded =>
      pairState == 3 && reachable ? [for (final p in supported) if (isEnabled(p)) p] : const [];
  String get path => '$_root/devices/$id';
}

class MockKdc {
  MockKdc(this.address);

  final DBusAddress address;
  DBusClient? _bus;
  final devices = <String, MockDevice>{};
  String announcedName = 'desk';
  List<String> customDevices = [];

  /// Every method call, as "interface.method arg arg" (device id first).
  final calls = <String>[];
  final _objects = <String, _Object>{};
  int searches = 0;

  DBusClient get bus => _bus!;

  Future<void> start() async {
    _bus = DBusClient(address);
    // Objects first: a watcher reads them as soon as the name appears.
    await _register(_root, _daemon);
    for (final d in devices.values) {
      await _publish(d);
    }
    await bus.requestName(_service);
  }

  /// The daemon stops: its name goes.
  Future<void> stop() async {
    final b = _bus;
    _bus = null;
    _objects.clear();
    await b?.close();
  }

  Future<void> add(MockDevice d) async {
    devices[d.id] = d;
    if (_bus == null) return;
    await _publish(d);
    await _signal(_root, '$_service.daemon', 'deviceAdded', [DBusString(d.id)]);
    await _signal(_root, '$_service.daemon', 'deviceListChanged');
  }

  Future<void> remove(String id) async {
    final d = devices.remove(id)!;
    for (final path in _objects.keys.where((p) => p == d.path || p.startsWith('${d.path}/')).toList()) {
      await bus.unregisterObject(_objects.remove(path)!);
    }
    await _signal(_root, '$_service.daemon', 'deviceRemoved', [DBusString(id)]);
    await _signal(_root, '$_service.daemon', 'deviceListChanged');
  }

  /// Tell watchers that [d] changed, after a test changed its fields.
  Future<void> changed(MockDevice d) async {
    await _publish(d);
    await _signal(d.path, _device, 'reachableChanged', [DBusBoolean(d.reachable)]);
    await _signal(d.path, _device, 'pairStateChanged', [DBusInt32(d.pairState)]);
    await _signal(d.path, _device, 'pluginsChanged');
  }

  Future<void> pairingFailed(MockDevice d, String why) async {
    d.pairState = 0;
    await _signal(d.path, _device, 'pairingFailed', [DBusString(why)]);
    await _signal(d.path, _device, 'pairStateChanged', [const DBusInt32(0)]);
  }

  Future<void> received(MockDevice d, String url) =>
      _signal('${d.path}/share', '$_device.share', 'shareReceived', [DBusString(url)]);

  Future<void> notify(MockDevice d, String id, MockNotification n) async {
    d.notifications[id] = n;
    await _publish(d);
    await _signal('${d.path}/notifications', '$_device.notifications', 'notificationPosted', [DBusString(id)]);
  }

  Future<void> _signal(String path, String interface, String name, [List<DBusValue> values = const []]) =>
      bus.emitSignal(path: DBusObjectPath(path), interface: interface, name: name, values: values);

  Future<void> _register(String path, _Object Function(String) make) async {
    if (_objects.containsKey(path)) return;
    final o = _objects[path] = make(path);
    await bus.registerObject(o);
  }

  Future<void> _publish(MockDevice d) async {
    await _register(d.path, (p) => _deviceObject(p, d));
    for (final (plugin, iface) in const [
      ('battery', 'battery'),
      ('findmyphone', 'findmyphone'),
      ('share', 'share'),
      ('clipboard', 'clipboard'),
      ('notifications', 'notifications'),
      ('mprisremote', 'mprisremote'),
      ('remotesystemvolume', 'remotesystemvolume'),
      ('remotecommands', 'remotecommands'),
      ('sftp', 'sftp'),
    ]) {
      await _register('${d.path}/$plugin', (p) => _pluginObject(p, d, '$_device.$iface'));
    }
    for (final id in d.notifications.keys.toList()) {
      await _register('${d.path}/notifications/$id', (p) => _notificationObject(p, d, id));
    }
  }

  // --- the objects

  _Object _daemon(String path) => _Object(
        path,
        '$_service.daemon',
        () => {'customDevices': DBusArray.string(customDevices)},
        (name, args) async {
          switch (name) {
            case 'devices':
              return [DBusArray.string(devices.keys)];
            case 'announcedName':
              return [DBusString(announcedName)];
            case 'setAnnouncedName':
              announcedName = args.first.asString();
            case 'forceOnNetworkChange':
              searches++;
            default:
              return null;
          }
          return [];
        },
        set: (name, value) => customDevices = value.asStringArray().toList(),
      );

  _Object _deviceObject(String path, MockDevice d) => _Object(
        path,
        _device,
        () => {
          'name': DBusString(d.name),
          'type': DBusString(d.type),
          'isReachable': DBusBoolean(d.reachable),
          'pairState': DBusInt32(d.pairState),
          'verificationKey': DBusString(d.key),
          'reachableAddresses': DBusArray.string(d.reachable ? ['192.168.1.20'] : []),
          'supportedPlugins': DBusArray.string(d.supported),
        },
        (name, args) async {
          calls.add(['${d.id} device.$name', ...args.map((a) => '${a.toNative()}')].join(' '));
          switch (name) {
            case 'loadedPlugins':
              return [DBusArray.string(d.loaded)];
            case 'isPluginEnabled':
              return [DBusBoolean(d.isEnabled(args.first.asString()))];
            case 'setPluginEnabled':
              d.enabled[args[0].asString()] = args[1].asBoolean();
              await _signal(path, _device, 'pluginsChanged');
            case 'requestPairing':
              d.pairState = 1;
              await changed(d);
            case 'acceptPairing':
              d.pairState = 3;
              await changed(d);
            case 'cancelPairing' || 'unpair':
              d.pairState = 0;
              await changed(d);
            default:
              return null;
          }
          return [];
        },
      );

  _Object _pluginObject(String path, MockDevice d, String interface) {
    final plugin = interface.split('.').last;
    return _Object(
      path,
      interface,
      () => switch (plugin) {
        'battery' => {'charge': DBusInt32(d.charge), 'isCharging': DBusBoolean(d.charging)},
        'mprisremote' => {
            'playerList': DBusArray.string(d.players),
            'player': DBusString(d.player),
            'title': DBusString(d.title),
            'artist': DBusString(d.artist),
            'isPlaying': DBusBoolean(d.playing),
            'volume': DBusInt32(d.volume),
          },
        'remotesystemvolume' => {'sinks': DBusArray.byte(utf8.encode(jsonEncode(d.sinks)))},
        'remotecommands' => {'commands': DBusArray.byte(utf8.encode(jsonEncode(d.commands)))},
        _ => const <String, DBusValue>{},
      },
      (name, args) async {
        calls.add(['${d.id} $plugin.$name', ...args.map((a) => '${a.toNative()}')].join(' '));
        switch (name) {
          case 'activeNotifications':
            return [DBusArray.string(d.notifications.keys)];
          case 'isMounted':
            return [DBusBoolean(d.mounted)];
          case 'getMountError':
            return [DBusString(d.mountError)];
          case 'mount':
            if (d.mountFails) {
              d.mountError = 'Permission denied';
            } else {
              d.mounted = true;
            }
          case 'unmount':
            d.mounted = false;
            await _signal(path, interface, 'unmounted');
          case 'mountPoint':
            return [DBusString('/run/user/1000/${d.id}')];
          case 'getDirectories':
            return [DBusDict.stringVariant({'/run/user/1000/${d.id}/storage': const DBusString('All files')})];
          case 'ring' || 'sendClipboard' || 'shareUrls' || 'shareUrl' || 'shareText' || 'sendVolume':
          case 'sendReply' || 'triggerCommand' || 'sendAction' || 'requestPlayerList':
            break;
          default:
            return null;
        }
        return [];
      },
      set: (name, value) {
        calls.add('${d.id} $plugin.set $name ${value.toNative()}');
        if (name == 'volume') d.volume = value.asInt32();
        if (name == 'player') d.player = value.asString();
      },
    );
  }

  _Object _notificationObject(String path, MockDevice d, String id) => _Object(
        path,
        '$_device.notifications.notification',
        () {
          final n = d.notifications[id];
          return n == null
              ? const {}
              : {
                  'appName': DBusString(n.app),
                  'title': DBusString(n.title),
                  'text': DBusString(n.text),
                  'ticker': DBusString('${n.title}: ${n.text}'),
                  'dismissable': DBusBoolean(n.dismissable),
                  'replyId': DBusString(n.reply ? 'r-$id' : ''),
                };
        },
        (name, args) async {
          calls.add(['${d.id} notification$id.$name', ...args.map((a) => '${a.toNative()}')].join(' '));
          if (name == 'dismiss') {
            d.notifications.remove(id);
            await _signal(
                '${d.path}/notifications', '$_device.notifications', 'notificationRemoved', [DBusString(id)]);
          }
          return [];
        },
      );
}

class _Object extends DBusObject {
  _Object(String path, this.interface, this.properties, this.method, {this.set}) : super(DBusObjectPath(path));

  final String interface;
  final Map<String, DBusValue> Function() properties;

  /// Returns null for a method that doesn't exist.
  final Future<List<DBusValue>?> Function(String name, List<DBusValue> args) method;
  final void Function(String name, DBusValue value)? set;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != interface) return DBusMethodErrorResponse.unknownInterface();
    final r = await method(call.name, call.values);
    return r == null ? DBusMethodErrorResponse.unknownMethod() : DBusMethodSuccessResponse(r);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(interface == this.interface ? properties() : const {});

  @override
  Future<DBusMethodResponse> setProperty(String interface, String name, DBusValue value) async {
    set?.call(name, value);
    return DBusMethodSuccessResponse();
  }
}
