// smelter list | remove ID | inspect FILE
import 'dart:convert';
import 'dart:io';

import 'analyse.dart';
import 'archive.dart';
import 'base.dart';
import 'inspect.dart';
import 'install.dart';

const usage = '''
smelter [FILE]                 open the window
smelter inspect FILE [--json]  what the file is and what installing would do
smelter list [--json]          what Smelter installed
smelter remove ID [--delete-data]
''';

/// `smelter-cli boxed analyse|unpack JSON`: what runs inside the box, on
/// /in/file, with /work the only place to write. The answer is one JSON line.
Future<int> boxedCli(List<String> args, Env outer, StringSink out) async {
  final options = jsonDecode(args[1]) as Map<String, dynamic>;
  final env = Env(outer.vars,
      libDirs: (options['libDirs'] as List).cast<String>(),
      limits: Limits(
        maxTotal: options['maxTotal'] as int,
        maxFiles: options['maxFiles'] as int,
        maxRatio: options['maxRatio'] as int,
        ratioFloor: options['ratioFloor'] as int,
        time: Duration(seconds: options['seconds'] as int),
      ));
  try {
    if (args[0] == 'analyse') {
      final info = await analyse('/in/file', options['name'] as String, env);
      out.writeln(jsonEncode(info.boxJson()));
    } else {
      final more = (options['more'] as List).cast<String>();
      final format = Format.values.byName(more[0]);
      final stage = env.stage();
      try {
        final (tar, entries) = await payload(format, File('/in/file'), env, stage);
        final plan = planUnpack(env, tar, entries, more[1]);
        Directory('/work/out').createSync();
        final run = unpack(tar, plan.tree, plan.wanted, '/work/out');
        await markExecutables(env, run);
        out.writeln(jsonEncode({
          'exec': plan.exec,
          'args': plan.args,
          'icon': plan.icon,
          'comment': plan.comment,
          'categories': plan.categories,
          'fieldCode': plan.fieldCode,
          'left': plan.left,
        }));
      } finally {
        removeTree(env, stage.path);
      }
    }
  } on Refused catch (e) {
    out.writeln(jsonEncode({'refusal': e.reason}));
  } on ProcessException catch (e) {
    // EAGAIN, ENOMEM: a tool could not be started for want of room.
    if (e.errorCode != 11 && e.errorCode != 12) rethrow;
    out.writeln(jsonEncode({'short': true}));
  } on OutOfMemoryError {
    out.writeln(jsonEncode({'short': true}));
  }
  return 0;
}

Future<int> cli(List<String> args, Env env, {required StringSink out, required StringSink err}) async {
  if (args.length == 3 && args[0] == 'boxed') return boxedCli(args.sublist(1), env, out);
  final end = args.indexOf('--');
  final flags = (end < 0 ? args : args.sublist(0, end)).where((a) => a.startsWith('--')).toSet();
  final rest = [
    ...(end < 0 ? args : args.sublist(0, end)).where((a) => !a.startsWith('--')),
    if (end >= 0) ...args.sublist(end + 1),
  ];
  final json = flags.contains('--json');
  final command = rest.isEmpty ? '' : rest.removeAt(0);
  const pretty = JsonEncoder.withIndent('  ');
  try {
    final engine = Engine(env);
    switch (command) {
      case 'list' when rest.isEmpty:
        final all = engine.list();
        if (json) {
          out.writeln(pretty.convert([for (final m in all) m.toJson()]));
        } else {
          for (final m in all) {
            out.writeln('${m.id}\t${m.name}\t${m.version}');
          }
        }
      case 'remove' when rest.length == 1:
        await engine.remove(rest.first, out.writeln, deleteData: flags.contains('--delete-data'));
      case 'inspect' when rest.length == 1:
        final i = await inspect(rest.first, env);
        if (json) {
          out.writeln(pretty.convert(i.toJson()));
        } else {
          out.writeln('${i.name} ${i.version} (${i.format.label}, ${sizeText(i.fileSize)})');
          out.writeln(i.signature);
          for (final line in i.powers) {
            out.writeln('! $line');
          }
          for (final line in [...i.steps, ...i.warnings]) {
            out.writeln('- $line');
          }
          if (i.refusal.isNotEmpty) out.writeln('Cannot install: ${i.refusal}');
          if (i.script.isNotEmpty) out.writeln('Install script:\n${i.script}');
          for (final a in i.alternatives) {
            out.writeln('Also in ${a.source}: ${a.name} ${a.version}');
          }
        }
      default:
        err.write(usage);
        return 2;
    }
    return 0;
  } on Refused catch (e) {
    err.writeln(e.reason);
    if (e is ReaderFailed) err.writeln(e.detail);
  } on FileSystemException catch (e) {
    err.writeln('${e.message}: ${clean(e.path, 200)}');
  }
  return 1;
}
