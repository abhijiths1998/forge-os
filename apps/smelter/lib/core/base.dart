// What every part of Smelter shares: the limits hostile files are held to, the
// environment (folders and tools, so tests can stand in for both), and text
// that came out of a file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// A file Smelter won't open or install, with the reason in plain words.
class Refused implements Exception {
  Refused(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// The reader in the box ended without an answer. [detail] is for whoever looks
/// into it, never for the window: it ends with what the reader last wrote,
/// which can quote the file (made safe as by [clean]).
class ReaderFailed extends Refused {
  ReaderFailed(super.reason, this.detail);
  final String detail;
  @override
  String toString() => '$reason [$detail]';
}

/// Said when the computer, not the file, was the trouble.
const shortOfResources = 'The computer was short of memory or processes, so the file could not be read. '
    'This does not show that the file is damaged. Close other programs and try again.';

/// Said when a program reading the file was killed before it finished.
const stoppedEarly = 'Reading was stopped before it finished, because it took too long or memory ran out. '
    'This does not show that the file is damaged. Close other programs and try again.';

class Limits {
  const Limits({
    this.maxTotal = 8 << 30,
    this.maxFiles = 200000,
    this.maxRatio = 200,
    this.ratioFloor = 64 << 20,
    this.time = const Duration(minutes: 5),
  });

  /// Bytes a package may unpack to.
  final int maxTotal;
  final int maxFiles;

  /// Unpacked / packed, once past [ratioFloor] bytes.
  final int maxRatio;
  final int ratioFloor;
  final Duration time;

  void check(int unpacked, int packed) {
    if (unpacked > maxTotal) throw Refused('It unpacks to more than ${sizeText(maxTotal)}.');
    if (unpacked > ratioFloor && unpacked > max(packed, 1) * maxRatio) {
      throw Refused('It unpacks to over $maxRatio times its size, like a decompression bomb.');
    }
  }
}

class Env {
  Env(Map<String, String> vars,
      {this.libDirs = const ['/usr/lib', '/usr/lib32'], this.limits = const Limits(), this.systemRoot = '', String? cli})
      : vars = Map.of(vars),
        cli = cli ?? '${File(Platform.resolvedExecutable).parent.path}/smelter-cli';

  factory Env.system() => Env(Platform.environment);

  /// Put before the absolute paths of [system]; only tests set it.
  final String systemRoot;

  /// The command line program, which the box runs.
  final String cli;

  /// A system program by its absolute path, never looked up in PATH: the box's
  /// tools, pacman and pkexec.
  String system(String path) => '$systemRoot$path';

  bool has(String path) => File(system(path)).existsSync();

  /// Starts the box; installed beside the command line program.
  String get launcher => '${File(cli).parent.path}/smelter-box';

  final Map<String, String> vars;

  /// Where the system's shared libraries are (to tell what a foreign program lacks).
  final List<String> libDirs;
  final Limits limits;

  String get home => vars['HOME'] ?? (throw Refused('HOME is not set.'));
  String get dataHome => _xdg('XDG_DATA_HOME', '.local/share');
  String get cacheHome => _xdg('XDG_CACHE_HOME', '.cache');
  String get root => '$dataHome/smelter';

  String _xdg(String name, String fallback) {
    final v = vars[name];
    return v != null && v.startsWith('/') ? v : '$home/$fallback';
  }

  /// The tool's path from this environment's PATH, or null.
  String? which(String tool) {
    for (final dir in (vars['PATH'] ?? '').split(':')) {
      if (!dir.startsWith('/')) continue;
      final f = '$dir/$tool';
      final s = FileStat.statSync(f);
      if (s.type == FileSystemEntityType.file && s.mode & 0x49 != 0) return f;
    }
    return null;
  }

  String need(String tool, [String? why]) =>
      which(tool) ?? (throw Refused('$tool is not installed${why == null ? '' : ', and $why'}.'));

  /// Runs a tool (never through a shell) and returns its output, capped.
  Future<ProcessResult> run(String tool, List<String> args,
      {int cap = 4 << 20, Duration timeout = const Duration(seconds: 30), Map<String, String>? extra}) async {
    final path = tool.startsWith('/') ? (has(tool) ? system(tool) : null) : which(tool);
    if (path == null) return ProcessResult(0, 127, '', '$tool is not installed');
    final p = await Process.start(path, args,
        environment: {...vars, 'LC_ALL': 'C.UTF-8', ...?extra}, includeParentEnvironment: false);
    unawaited(p.stdin.close().catchError((_) {}));
    final out = BytesBuilder(), err = BytesBuilder();
    var over = false;
    Future<void> drain(Stream<List<int>> s, BytesBuilder b) => s.forEach((d) {
          if (b.length + d.length > cap) {
            over = true;
            p.kill(ProcessSignal.sigkill);
          } else {
            b.add(d);
          }
        });
    final timer = Timer(timeout, () => p.kill(ProcessSignal.sigkill));
    await Future.wait([drain(p.stdout, out), drain(p.stderr, err)]);
    final code = await p.exitCode;
    timer.cancel();
    if (over) throw Refused('It produced far more output than a real package would.');
    return ProcessResult(p.pid, code, utf8.decode(out.takeBytes(), allowMalformed: true),
        utf8.decode(err.takeBytes(), allowMalformed: true));
  }

  /// A private folder for unpacking, removed by the caller.
  Directory stage() {
    Directory('$cacheHome/smelter').createSync(recursive: true);
    return Directory('$cacheHome/smelter').createTempSync('stage-$pid-');
  }
}

/// Deletes [path] without following any link, even when what is in it was made
/// read-only.
void removeTree(Env env, String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return;
  if (type != FileSystemEntityType.directory) {
    Link(path).deleteSync();
    return;
  }
  // GNU chmod -R changes no link it meets on the way.
  Process.runSync(env.which('chmod') ?? '/usr/bin/chmod', ['-R', 'u+rwX', '--', path]);
  Directory(path).deleteSync(recursive: true);
}

/// Removes what earlier runs left behind when they were killed. A stage is
/// named for its process, and left alone while that is alive.
void sweepStages(Env env) {
  for (final base in ['${env.cacheHome}/smelter', '${env.root}/staging']) {
    if (FileSystemEntity.typeSync(base, followLinks: false) != FileSystemEntityType.directory) continue;
    for (final e in Directory(base).listSync(followLinks: false)) {
      final m = RegExp(r'^(?:stage|s)-(?:(\d+)-)?').firstMatch(e.path.split('/').last);
      if (m == null) continue;
      try {
        final owner = m[1];
        if (owner != null ? Directory('/proc/$owner').existsSync() : DateTime.now().difference(e.statSync().modified).inHours < 24) {
          continue;
        }
        removeTree(env, e.path);
      } on FileSystemException {
        // Someone else's to remove, or gone already.
      }
    }
  }
}

/// Text from a file, made safe to show: one line, no control or
/// direction-override characters, not endless.
String clean(String? s, [int max = 200]) {
  if (s == null) return '';
  final t = s
      // Every control, format (direction overrides, zero width, tags) and
      // line separator character.
      .replaceAll(RegExp(r' *(?:[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Cs}] *)+', unicode: true), ' ')
      .trim();
  return t.length > max ? '${t.substring(0, max)}…' : t;
}

/// Text to be read in full, such as a script: nothing is cut, and whatever
/// would not show (or would show as something else) is written out as `<U+XXXX>`.
String visible(String s) => s.replaceAllMapped(
    RegExp(r'(?![\n\t ])[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Zl}\p{Zp}\p{Zs}]', unicode: true),
    (m) => '<U+${m[0]!.runes.first.toRadixString(16).toUpperCase().padLeft(4, '0')}>');

/// A safe id and folder name from a package's name.
String slug(String s) {
  var t = s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9._-]+'), '-').replaceAll(RegExp(r'\.{2,}'), '.');
  t = t.replaceAll(RegExp(r'^[._-]+|[._-]+$'), '');
  if (t.length > 60) t = t.substring(0, 60);
  return t.isEmpty ? 'app' : t;
}

bool validId(String id) => RegExp(r'^[a-z0-9][a-z0-9._-]{0,80}$').hasMatch(id) && !id.contains('..');

String sizeText(int bytes) {
  if (bytes < 1024) return '$bytes bytes';
  var v = bytes / 1024;
  for (final unit in ['KB', 'MB', 'GB']) {
    if (v < 1024 || unit == 'GB') return '${v.toStringAsFixed(v < 10 ? 1 : 0)} $unit';
    v /= 1024;
  }
  return '$bytes bytes';
}
