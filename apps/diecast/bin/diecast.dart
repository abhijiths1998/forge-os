// The `diecast` command. With no arguments it opens the window.
import 'dart:io';

import 'package:diecast/core/browser.dart';
import 'package:diecast/core/fetch.dart';
import 'package:diecast/core/site.dart';
import 'package:diecast/core/store.dart';
import 'package:diecast/core/urls.dart';

const usage = '''
diecast: websites as apps

  diecast                          open the window
  diecast add URL [--name NAME] [--shared] [--allow-http]
  diecast list
  diecast open ID
  diecast remove ID [--keep-data] [--yes]

--shared      use the browser's normal profile (default: sign-in kept separate)
--allow-http  accept a plain http address
--keep-data   leave the app's sign-in data in place
''';

Future<void> main(List<String> args) async {
  final store = Store(Platform.environment);
  try {
    exitCode = await run(store, args);
  } on Refused catch (e) {
    stderr.writeln('diecast: ${e.message}');
    if (e.insecure) stderr.writeln('To use it all the same, add --allow-http.');
    // Started from the launcher there is no terminal to read this.
    if (args.firstOrNull == 'open' && !stderr.hasTerminal) {
      try {
        await Process.run('notify-send', ['--app-name=Diecast', 'Diecast', e.message]);
      } on ProcessException {
        // No notifications here.
      }
    }
    exitCode = 1;
  } on FileSystemException catch (e) {
    stderr.writeln('diecast: ${e.message}: ${e.path}');
    exitCode = 1;
  }
}

Future<int> run(Store store, List<String> args) async {
  if (args.isEmpty || args.first.startsWith('--new') || args.first.startsWith('--show')) {
    final ui = '${File(Platform.resolvedExecutable).parent.path}/diecast';
    if (!File(ui).existsSync()) {
      stdout.write(usage);
      return 2;
    }
    await Process.start(ui, args, mode: ProcessStartMode.detached);
    return 0;
  }
  final command = args.first;
  final flags = <String>{};
  final rest = <String>[];
  String? name;
  for (var i = 1; i < args.length; i++) {
    final a = args[i];
    if (a == '--name' && i + 1 < args.length) {
      name = args[++i];
    } else if (a.startsWith('--name=')) {
      name = a.substring(7);
    } else if (a.startsWith('--')) {
      flags.add(a);
    } else {
      rest.add(a);
    }
  }
  bool only(int count, List<String> allowed) => rest.length == count && flags.every(allowed.contains);

  switch (command) {
    case 'add' when only(1, ['--shared', '--allow-http']):
      final allowHttp = flags.contains('--allow-http');
      final url = normaliseUrl(rest.first, allowHttp: allowHttp);
      final site = await lookUp(url, Fetcher(allowHttp: allowHttp));
      if (site.note != null) stderr.writeln('diecast: could not read the page (${site.note}).');
      final app = store.add(
          name: name ?? site.name, url: url, shared: flags.contains('--shared'), icon: site.icons.firstOrNull?.png);
      stdout.writeln('Added ${app.name} (${app.id}).');
      if (findBrowser(store.env) == null) stderr.writeln('diecast: $noBrowser');
    case 'list' when only(0, []):
      for (final a in store.apps()) {
        stdout.writeln('${a.id}\t${a.name}\t${a.url}\t${a.shared ? 'shared' : 'separate'}');
      }
    case 'open' when only(1, []):
      await store.open(rest.first);
    case 'remove' when only(1, ['--keep-data', '--yes']):
      final plan = store.planRemoval(rest.first, keepData: flags.contains('--keep-data'));
      stdout.writeln('Removing ${plan.app.name} deletes:');
      for (final f in plan.files) {
        stdout.writeln('  $f');
      }
      if (plan.data != null) {
        stdout.writeln('  ${plan.data}/  (its sign-in data)');
      } else if (plan.app.shared) {
        stdout.writeln('Nothing in the browser\'s own profile is touched.');
      } else {
        stdout.writeln('Its sign-in data stays.');
      }
      if (!flags.contains('--yes')) {
        if (!stdin.hasTerminal) throw Refused('Not removed: confirm in a terminal or add --yes.');
        stdout.write('Remove? [y/N] ');
        final answer = stdin.readLineSync()?.trim().toLowerCase();
        if (answer != 'y' && answer != 'yes') {
          stdout.writeln('Not removed.');
          return 1;
        }
      }
      store.remove(plan);
      stdout.writeln('Removed.');
    case 'help' || '--help' || '-h':
      stdout.write(usage);
    default:
      stderr.write(usage);
      return 2;
  }
  return 0;
}
