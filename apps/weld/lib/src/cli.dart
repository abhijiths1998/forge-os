// `weld status --json`, `weld send`, `weld ring` and `weld clipboard`, for the
// rest of the desktop. Pure Dart: no window, and nothing is started.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'client.dart';
import 'model.dart';
import 'sanitize.dart';

const usage = '''
weld                      open Weld
weld status [--json]      devices and their state
weld send FILE…           send files to a device
weld ring                 make a device ring
weld clipboard            send the clipboard to a device
  --device NAME|ID        which device (needed when several are reachable)
''';

Map<String, Object?> statusJson(WeldClient c) => {
      'daemon': switch (c.state) {
        DaemonState.running => 'running',
        DaemonState.stopped => 'stopped',
        DaemonState.notInstalled => 'not-installed',
        DaemonState.unknown => 'unknown',
      },
      'devices': [
        for (final d in c.devices.values)
          {
            'id': d.id,
            'name': d.name,
            'type': d.type,
            'paired': d.paired,
            'reachable': d.reachable,
            'pairing': d.pairing.name,
            'battery': d.battery,
            'charging': d.battery == null ? null : d.charging,
            'notifications': d.notifications.length,
          }
      ],
    };

/// The device meant: the one named, else the only one that can be used.
Device pickDevice(WeldClient c, String? wanted) {
  if (c.state == DaemonState.notInstalled) throw WeldError('KDE Connect isn’t installed (package: kdeconnect).');
  if (c.state != DaemonState.running) throw WeldError('KDE Connect isn’t running: open Weld to start it.');
  final usable = c.devices.values.where((d) => d.paired && d.reachable).toList();
  if (wanted != null) {
    final m = usable.where((d) => d.id == wanted || d.name.toLowerCase() == wanted.toLowerCase()).toList();
    if (m.length == 1) return m.first;
    throw WeldError(m.isEmpty ? 'No paired, reachable device is called “${clean(wanted)}”.' : 'Several devices are called that: use the id.');
  }
  if (usable.isEmpty) throw WeldError('No paired device is reachable.');
  if (usable.length > 1) {
    throw WeldError('Several devices are reachable: add --device (${usable.map((d) => d.name).join(', ')}).');
  }
  return usable.first;
}

/// Returns the exit status: 0 done, 1 couldn't, 2 wrong usage.
Future<int> runCli(List<String> argv,
    {WeldClient? client, StringSink? out, StringSink? err}) async {
  final o = out ?? stdout, e = err ?? stderr;
  final args = [...argv];
  String? device;
  var json = false;
  final rest = <String>[];
  var literal = false;
  for (var i = 1; i < args.length; i++) {
    final a = args[i];
    if (!literal && a == '--') {
      literal = true;
    } else if (!literal && a == '--device' && i + 1 < args.length) {
      device = args[++i];
    } else if (!literal && a == '--json') {
      json = true;
    } else if (!literal && a.startsWith('--')) {
      e.write(usage);
      return 2;
    } else {
      rest.add(a);
    }
  }
  final verb = args.isEmpty ? '' : args.first;
  if (!const {'status', 'send', 'ring', 'clipboard'}.contains(verb) ||
      (verb == 'send') == rest.isEmpty) {
    e.write(usage);
    return 2;
  }
  final c = client ?? WeldClient();
  try {
    await c.start();
    if (verb == 'status') {
      if (json) {
        o.writeln(jsonEncode(statusJson(c)));
      } else {
        o.writeln('KDE Connect: ${statusJson(c)['daemon']}');
        for (final d in c.devices.values) {
          o.writeln('${d.name}: ${d.paired ? 'paired' : 'not paired'}, ${d.reachable ? 'reachable' : 'offline'}'
              '${d.battery == null ? '' : ', battery ${d.battery}%'}');
        }
      }
      return 0;
    }
    final d = pickDevice(c, device);
    switch (verb) {
      case 'ring':
        await c.ring(d.id);
      case 'clipboard':
        await c.sendClipboard(d.id);
      case 'send':
        final t = await c.sendFiles(d.id, rest);
        var shown = -1;
        final ended = Completer<void>();
        void check() {
          final percent = ((t.fraction ?? 0) * 100).floor();
          if (t.state == TransferState.sending && percent ~/ 10 > shown ~/ 10) e.writeln('$percent %');
          shown = percent;
          if (t.state != TransferState.sending && !ended.isCompleted) ended.complete();
        }
        c.onChange = check;
        check();
        await ended.future;
        if (t.state == TransferState.failed) throw WeldError(t.error ?? 'The transfer failed.');
        e.writeln(t.state == TransferState.done
            ? 'Sent to ${d.name}.'
            : 'Handed to KDE Connect for ${d.name}.');
    }
    return 0;
  } on WeldError catch (x) {
    e.writeln(x.message);
    return 1;
  } catch (x) {
    e.writeln('weld: ${clean('$x', max: 300)}');
    return 1;
  } finally {
    if (client == null) await c.close();
  }
}
