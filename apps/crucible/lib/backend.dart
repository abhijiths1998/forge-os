// Everything the screens need from the computer. `LiveBackend` talks to
// crucible-core (unprivileged) and crucible-run (root, on the live stick).
//
// The password crosses to crucible-run on its stdin only: never an argument, a
// file or a log.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef Json = Map<String, dynamic>;

/// Facts about the running computer for the top of the screen and the checks.
class Machine {
  const Machine({this.network = '', this.power = '', this.onBattery = false, this.graphics = ''});

  final String network;
  final String power;
  final bool onBattery;
  final String graphics;

  @override
  bool operator ==(Object other) =>
      other is Machine && other.network == network && other.power == power && other.onBattery == onBattery && other.graphics == graphics;

  @override
  int get hashCode => Object.hash(network, power, onBattery, graphics);
}

class BackendError implements Exception {
  BackendError(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class Backend {
  /// The disks, languages and keyboards.
  Future<Json> probe();

  /// What the NTFS partitions allow (needs root; reads only).
  Future<List<dynamic>> inspect();

  /// {"summary":…, "plan":…}, or a BackendError saying why not.
  Future<Json> plan(Json choice, List<dynamic> ntfs);

  /// The events of one install, ending with "done" or "failed".
  Stream<Json> install(Json plan, String password);

  Future<Machine> machine();

  /// forge-tier's choices for this computer: {proposed, items}; empty if it
  /// can't say.
  Future<Json> tiers();

  /// The program groups setup can download, as {id, name, description}; none
  /// when the list isn't there or is broken.
  Future<List<Json>> groups();
  /// Each zone with its country, by city.
  Future<List<(String, String)>> timezones();
  Future<String> localTime(String zone);

  /// The live session types with this layout from now on.
  Future<void> setKeyboard(String layout, String variant);
  Future<void> openPartitionEditor();
  Future<void> openWifi();
  Future<String> readLog(String path);
  Future<void> restart();
}

/// Starts a program and leaves it to itself.
typedef Launch = Future<void> Function(String program, List<String> arguments);

Future<void> _detached(String program, List<String> arguments) async {
  await Process.start(program, arguments, mode: ProcessStartMode.detached);
}

/// Off the Forge OS live medium nothing real is started: no restart, no
/// partition editor, no crucible-core or crucible-run. Only stand-ins run.
/// The city a time zone is named after.
String zoneCity(String zone) => zone.split('/').last.replaceAll('_', ' ');

class LiveBackend implements Backend {
  static const restartCommand = 'systemctl --no-ask-password reboot || sudo -n systemctl reboot';

  /// [root] and [launch] are for tests.
  LiveBackend({Map<String, String>? environment, this.root = '', this.launch = _detached}) : _env = environment ?? Platform.environment;

  final Map<String, String> _env;
  final String root;
  final Launch launch;

  static const offMedium = 'Setup only runs from the Forge OS USB stick.';

  /// The live image's own marks, the ones crucible-run also asks for.
  bool get _live => Directory('$root/run/archiso/airootfs').existsSync() && _read('$root/proc/cmdline').split(RegExp(r'\s+')).contains('archisobasedir=forge');

  String _beside(String name) {
    final path = '${File(Platform.resolvedExecutable).parent.path}/$name';
    return File(path).existsSync() ? path : '/usr/bin/$name';
  }

  List<String> _core(String what) {
    final stand = _env['CRUCIBLE_CORE'];
    if (stand == null && !_live) throw BackendError(offMedium);
    return [stand ?? _beside('crucible-core'), what];
  }

  /// The root part, through sudo (the live user needs no password for it).
  /// CRUCIBLE_RUN replaces it, without sudo, for screenshots and tests.
  List<String> _run(String what) {
    final stand = _env['CRUCIBLE_RUN'];
    if (stand == null && !_live) throw BackendError(offMedium);
    return stand != null ? [stand, what] : ['sudo', '-n', '/usr/bin/crucible-run', what];
  }

  Future<String> _output(List<String> command, {String? input}) async {
    final Process p;
    try {
      p = await Process.start(command.first, command.sublist(1));
    } on ProcessException {
      throw BackendError('A part of setup is missing (${command.first}).');
    }
    if (input != null) p.stdin.write(input);
    await p.stdin.close().catchError((_) {});
    final out = p.stdout.transform(utf8.decoder).join();
    final err = p.stderr.transform(utf8.decoder).join();
    final code = await p.exitCode;
    final text = await out;
    if (code != 0) {
      Object? j;
      try {
        j = jsonDecode(text);
      } catch (_) {}
      if (j is Map && (j['error'] ?? j['message']) is String) throw BackendError((j['error'] ?? j['message']) as String);
      final why = (await err).trim();
      throw BackendError(why.isEmpty ? 'Setup could not look at this computer.' : why.split('\n').last);
    }
    return text;
  }

  @override
  Future<Json> probe() async => jsonDecode(await _output(_core('probe'))) as Json;

  @override
  Future<List<dynamic>> inspect() async => jsonDecode(await _output(_run('inspect'))) as List<dynamic>;

  @override
  Future<Json> plan(Json choice, List<dynamic> ntfs) async =>
      jsonDecode(await _output(_core('plan'), input: jsonEncode({'choice': choice, 'ntfs': ntfs}))) as Json;

  @override
  Stream<Json> install(Json plan, String password) async* {
    final List<String> command;
    try {
      command = _run('install');
    } on BackendError catch (e) {
      yield {'type': 'failed', 'message': e.message, 'disk_state': 'Nothing on any disk was changed.', 'log': ''};
      return;
    }
    final Process p;
    try {
      p = await Process.start(command.first, command.sublist(1));
    } on ProcessException {
      yield {'type': 'failed', 'message': 'A part of setup is missing.', 'disk_state': 'Nothing on any disk was changed.', 'log': ''};
      return;
    }
    p.stdin.writeln(jsonEncode(plan));
    p.stdin.writeln(jsonEncode({'password': password}));
    await p.stdin.close().catchError((_) {});
    p.stderr.drain<void>().ignore();
    var ended = false;
    await for (final line in p.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
      final Object? event;
      try {
        event = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (event is Json) {
        ended = ended || event['type'] == 'done' || event['type'] == 'failed';
        yield event;
      }
    }
    if (!ended) {
      // Never let a silent stop look like anything but a failure.
      yield {
        'type': 'failed',
        'message': 'Setup stopped without saying why.',
        'disk_state': 'The disk may be partly written. Don’t rely on it until setup has finished once.',
        'log': '/var/log/crucible.log',
      };
    }
  }

  static String _read(String path) {
    try {
      return File(path).readAsStringSync().trim();
    } catch (_) {
      return '';
    }
  }

  static List<Directory> _dirs(String path) {
    try {
      return Directory(path).listSync().map((e) => Directory(e.path)).toList()..sort((a, b) => a.path.compareTo(b.path));
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<Json> tiers() async {
    try {
      return jsonDecode(await _output([_env['CRUCIBLE_TIER'] ?? '/usr/bin/forge-tier', 'choices', '--json'])) as Json;
    } catch (_) {
      return {};
    }
  }

  @override
  Future<List<Json>> groups() async {
    try {
      // The live system's list, which is the one that gets copied.
      final list = jsonDecode(await File(_env['FORGE_GROUPS'] ?? '$root/usr/share/forge/groups.json').readAsString()) as Json;
      final found = <String, Json>{};
      for (final g in list['groups'] as List) {
        if (g case {'id': final String id, 'name': final String name, 'description': final String description, 'packages': final Map packages}
            when id.isNotEmpty && packages.isNotEmpty) {
          found[id] = {'id': id, 'name': name, 'description': description};
        }
      }
      return found.values.toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<Machine> machine() async {
    var network = 'Not connected';
    try {
      final r = await Process.run('nmcli', ['-t', '-f', 'TYPE,NAME', 'connection', 'show', '--active']);
      for (final line in (r.stdout as String).split('\n')) {
        if (line.startsWith('802-11-wireless:')) {
          network = 'Wi-Fi: ${line.substring(16).replaceAll(r'\:', ':')}';
          break;
        }
        if (line.startsWith('802-3-ethernet:')) network = 'Wired network';
      }
    } catch (_) {
      network = '';
    }
    var percent = '';
    var plugged = true;
    var batteries = false;
    for (final d in _dirs('/sys/class/power_supply')) {
      if (_read('${d.path}/type') == 'Battery' && _read('${d.path}/scope') != 'Device') {
        batteries = true;
        percent = _read('${d.path}/capacity');
        plugged = _read('${d.path}/status') != 'Discharging';
      }
    }
    final power = !batteries ? 'Mains power' : '${plugged ? 'Plugged in' : 'On battery'}${percent.isEmpty ? '' : ', $percent%'}';
    final vendors = _dirs('/sys/class/drm').map((d) => _read('${d.path}/device/vendor')).toSet();
    final graphics = vendors.contains('0x10de')
        ? 'NVIDIA driver included'
        : vendors.contains('0x1002')
            ? 'AMD, ready to use'
            : vendors.contains('0x8086')
                ? 'Intel, ready to use'
                : 'Standard driver';
    return Machine(network: network, power: power, onBattery: batteries && !plugged, graphics: graphics);
  }

  @override
  Future<List<(String, String)>> timezones() async {
    final zones = <String, String>{'UTC': ''};
    try {
      List<List<String>> table(String name) => [
            for (final line in File('/usr/share/zoneinfo/$name').readAsLinesSync())
              if (!line.startsWith('#')) line.split('\t'),
          ];
      final countries = {for (final f in table('iso3166.tab')) if (f.length > 1) f[0]: f[1]};
      for (final f in table('zone.tab')) {
        if (f.length > 2) zones[f[2]] = countries[f[0]] ?? '';
      }
    } catch (_) {}
    zones.putIfAbsent('Asia/Kolkata', () => 'India');
    return [for (final e in zones.entries) (e.key, e.value)]..sort((a, b) => zoneCity(a.$1).compareTo(zoneCity(b.$1)));
  }

  @override
  Future<String> localTime(String zone) async {
    try {
      final r = await Process.run('date', ['+%H:%M'], environment: {'TZ': zone});
      return (r.stdout as String).trim();
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> setKeyboard(String layout, String variant) async {
    // Only the live session's own settings: never anyone's real ones.
    if (!_live) return;
    final config = _env['XDG_CONFIG_HOME'] ?? '${_env['HOME']}/.config';
    final file = File('$config/forge/forge.toml');
    final old = file.existsSync() ? file.readAsStringSync() : '';
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(withKeyboard(old, layout, variant));
  }

  @override
  Future<void> openPartitionEditor() async {
    if (!_live) return;
    // As root over Wayland: GParted's own start asks for the password and then
    // uses X11, which lets no other user in, root neither, and it never opened.
    final screen = _env['WAYLAND_DISPLAY'] ?? 'wayland-1';
    final socket = screen.startsWith('/') ? screen : '${_env['XDG_RUNTIME_DIR'] ?? '/run/user/1000'}/$screen';
    await launch('sudo', ['-n', 'env', 'WAYLAND_DISPLAY=$socket', 'GDK_BACKEND=wayland', 'gparted']);
  }

  @override
  Future<void> openWifi() async {
    if (!_live) throw BackendError(offMedium);
    try {
      await launch('temper', const ['--page', 'network']);
    } on ProcessException {
      throw BackendError('Network settings can’t be opened from here. Use the desktop’s own network menu.');
    }
  }

  @override
  Future<String> readLog(String path) async {
    try {
      return await File(path).readAsString();
    } catch (_) {
      // Only root can read it.
      try {
        return await _output(_run('log'));
      } on BackendError {
        return 'The log could not be read ($path).';
      }
    }
  }

  @override
  Future<void> restart() async {
    // Refused to an ordinary user while another session is open (a console
    // someone signed in to); the stick's user may do it as root.
    if (_live) await launch('sh', const ['-c', restartCommand]);
  }
}

/// forge.toml's text with `[input]`'s keyboard set, everything else as it was.
String withKeyboard(String toml, String layout, String variant) {
  final lines = toml.isEmpty ? <String>[] : toml.trimRight().split('\n');
  final wanted = ['keyboard_layout = "$layout"', 'keyboard_variant = "$variant"'];
  final at = lines.indexWhere((l) => l.trim() == '[input]');
  if (at < 0) return [...lines, if (lines.isNotEmpty) '', '[input]', ...wanted, ''].join('\n');
  var end = lines.indexWhere((l) => l.trim().startsWith('['), at + 1);
  if (end < 0) end = lines.length;
  final kept = lines.sublist(at + 1, end).where((l) => !l.trimLeft().startsWith(RegExp(r'keyboard_(layout|variant)\s*=')));
  return [...lines.sublist(0, at + 1), ...wanted, ...kept, ...lines.sublist(end), ''].join('\n');
}
