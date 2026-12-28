// The box untrusted files are read in: bubblewrap with no network, a read-only
// /usr and nothing else, a small private /tmp, an empty home and only the one
// file; a seccomp filter; kernel limits on memory, processes, file size and
// time, and a watch on the disk it uses.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'base.dart';

class BoxLimits {
  const BoxLimits({
    this.memory = 1 << 30,
    this.tasks = 64,
    this.tmp = 256 << 20,
    this.cpuSeconds = 300,
    this.output = 8 << 20,
    this.work,
    this.reserve = 512 << 20,
  });

  /// Heap and private mappings of each process (RLIMIT_DATA), and of the whole
  /// box where systemd can give it a scope.
  final int memory;

  /// Processes and threads in the box (RLIMIT_NPROC in its own user namespace).
  final int tasks;
  final int tmp;
  final int cpuSeconds;

  /// Bytes of answer the box may give.
  final int output;

  /// Bytes it may leave in /work altogether; by default, two copies of the
  /// most a package may unpack to.
  final int? work;

  /// Disk space kept free: the box is not started, or is stopped, below this.
  final int reserve;
}

/// Whether systemd will give the box a scope of its own (not in a sandbox
/// without a user bus).
Future<bool> _scopes(Env env) async {
  if (env.vars['XDG_RUNTIME_DIR'] == null || !env.has('/usr/bin/systemd-run')) return false;
  final r = await env.run('/usr/bin/systemd-run', ['--user', '--scope', '--quiet', '--', '/usr/bin/true'],
      timeout: const Duration(seconds: 5));
  return r.exitCode == 0;
}

/// The command that runs [command] in the box. [file] is seen as /in/file and
/// [work], the only writable folder, as /work.
Future<List<String>> boxCommand(Env env, List<String> command,
    {String? file, required String work, BoxLimits limits = const BoxLimits()}) async {
  if (!env.has('/usr/bin/bwrap') || !env.has('/usr/bin/prlimit')) {
    throw Refused('Smelter reads files only inside its sandbox, which needs bubblewrap and util-linux. '
        'Install the bubblewrap package, then open the file again.');
  }
  if (!File(env.launcher).existsSync()) {
    throw Refused('Smelter\'s sandbox starter is missing. Install Smelter again.');
  }
  final bwrap = [
    env.launcher,
    env.system('/usr/bin/bwrap'),
    '--unshare-all', '--unshare-user', '--disable-userns', '--die-with-parent', '--new-session', '--clearenv',
    '--cap-drop', 'ALL',
    '--ro-bind', '/usr', '/usr',
    '--symlink', 'usr/bin', '/bin',
    '--symlink', 'usr/bin', '/sbin',
    '--symlink', 'usr/lib', '/lib',
    '--symlink', 'usr/lib', '/lib64',
    '--ro-bind-try', '/etc/ld.so.cache', '/etc/ld.so.cache',
    '--proc', '/proc',
    '--dev', '/dev',
    '--size', '${limits.tmp}', '--tmpfs', '/tmp',
    '--size', '1048576', '--tmpfs', '/home/box',
    '--ro-bind', env.cli, '/smelter-cli',
    if (file != null) ...['--ro-bind', File(file).resolveSymbolicLinksSync(), '/in/file'],
    '--bind', work, '/work',
    '--remount-ro', '/',
    '--setenv', 'HOME', '/home/box',
    '--setenv', 'PATH', '/usr/bin',
    '--setenv', 'LC_ALL', 'C.UTF-8',
    '--setenv', 'XDG_CACHE_HOME', '/work',
    '--chdir', '/work',
    '--',
    '/usr/bin/prlimit',
    '--data=${limits.memory}',
    '--nproc=${limits.tasks}',
    '--fsize=${env.limits.maxTotal + (64 << 20)}',
    '--cpu=${limits.cpuSeconds}',
    '--nofile=256',
    '--core=0',
    '--',
    ...command,
  ];
  if (!await _scopes(env)) return bwrap;
  return [
    env.system('/usr/bin/systemd-run'),
    '--user', '--scope', '--quiet',
    '-p', 'MemoryMax=${limits.memory * 2}',
    '-p', 'MemorySwapMax=0',
    '-p', 'TasksMax=${limits.tasks}',
    '--',
    ...bwrap,
  ];
}

class BoxResult {
  BoxResult(this.code, this.out, this.err);
  final int code;
  final Uint8List out;
  final String err;
}

Future<int> _free(Env env, String dir) async {
  final r = await env.run('/usr/bin/df', ['--output=avail', '-B1', '--', dir]);
  return int.tryParse((r.stdout as String).trim().split('\n').last.trim()) ??
      (throw Refused('Smelter cannot tell how much disk space is free.'));
}

Future<int> _used(String dir, int cap) async {
  var total = 0;
  try {
    await for (final e in Directory(dir).list(recursive: true, followLinks: false)) {
      if (e is File) total += max(0, (await e.stat()).size);
      if (total > cap) break;
    }
  } on FileSystemException {
    // Something vanished while being counted; the next round sees.
  }
  return total;
}

/// Runs [command] in the box, with a wall clock, a cap on its answer and one on
/// what it writes.
Future<BoxResult> runBox(Env env, List<String> command,
    {String? file, required String work, BoxLimits limits = const BoxLimits()}) async {
  final full = await boxCommand(env, command, file: file, work: work, limits: limits);
  final size = file == null ? 0 : File(file).lengthSync();
  if (await _free(env, work) < limits.reserve + 2 * size) {
    throw Refused('There is not enough free disk space to read this safely. Free some and try again.');
  }
  final cap = limits.work ?? 2 * env.limits.maxTotal + (64 << 20);
  final p = await Process.start(full.first, full.sublist(1), environment: env.vars, includeParentEnvironment: false);
  unawaited(p.stdin.close().catchError((_) {}));
  final out = BytesBuilder(), err = BytesBuilder();
  var over = false, late = false;
  final timer = Timer(env.limits.time, () {
    late = true;
    p.kill(ProcessSignal.sigkill);
  });
  var filled = false;
  final ended = Completer<void>();
  final watch = () async {
    var pause = const Duration(milliseconds: 100);
    while (!ended.isCompleted) {
      await Future.any([Future<void>.delayed(pause), ended.future]);
      if (ended.isCompleted) break;
      final clock = Stopwatch()..start();
      if (await _used(work, cap) > cap || await _free(env, work) < limits.reserve ~/ 2) {
        filled = true;
        p.kill(ProcessSignal.sigkill);
      }
      // A big tree takes a while to count: don't spend the time counting.
      if (clock.elapsed * 4 > pause) pause = clock.elapsed * 4;
    }
  }();
  await Future.wait([
    p.stdout.forEach((d) {
      if (out.length + d.length > limits.output) {
        over = true;
        p.kill(ProcessSignal.sigkill);
      } else {
        out.add(d);
      }
    }),
    // Only the end of it is kept: that is where the reason for stopping is.
    p.stderr.forEach((d) {
      err.add(d);
      if (err.length > 16384) {
        final all = err.takeBytes();
        err.add(all.sublist(all.length - 8192));
      }
    }),
  ]);
  final code = await p.exitCode;
  timer.cancel();
  ended.complete();
  await watch;
  // It may have written it all between two looks.
  if (filled || await _used(work, cap) > cap) throw Refused('It filled far more disk than a real package would, so it was stopped.');
  if (late) throw Refused('Reading it took too long, so it was stopped. If the computer is busy, try again later.');
  if (over) throw Refused('It produced far more output than a real package would.');
  return BoxResult(code, out.takeBytes(), utf8.decode(err.takeBytes(), allowMalformed: true));
}
