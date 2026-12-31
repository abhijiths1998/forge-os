// Installing, the record of what was added, opening and removing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'analyse.dart' show sha256Of;
import 'archive.dart';
import 'base.dart';
import 'desktop.dart';
import 'inspect.dart';
import 'manifest.dart';
import 'touchstone.dart';

export 'manifest.dart';
export 'touchstone.dart' show Broker, BoxRecord, Connect;

/// The only thing Smelter runs as the administrator.
const helperPath = '/usr/lib/smelter/smelter-root';

typedef Say = void Function(String line);

/// It may not be started before the user has decided what it may do.
class Undecided extends Refused {
  Undecided() : super('Decide what it may do first.');
}

/// The folder a removed app's box had for its own files, still there.
class Leftover {
  Leftover(this.name, this.app, this.path);
  final String name, app, path;
}

/// What the first-open sheet can switch on, by the broker's names.
const startingPermissions = ['network', 'notifications', 'files'];

class Engine {
  Engine(this.env, {this.connect = connectBroker}) {
    sweepStages(env);
    _migrate();
  }
  final Env env;
  final Connect connect;

  /// Whether Touchstone decides how this is started.
  static bool covers(String format) => const {'appimage', 'deb', 'rpm'}.contains(format);

  /// Whether it can run in a box: an AppImage as its one file, an unpacked
  /// package as its whole folder.
  static bool boxable(Manifest m) => covers(m.format);

  String get _manifests => '${env.root}/manifests';
  String appDir(String id) => '${env.root}/apps/$id';
  String desktopFile(String id) => '${env.dataHome}/applications/smelter-$id.desktop';

  List<Manifest> list() => installed(env);

  Manifest? find(String id) => list().where((m) => m.id == id).firstOrNull;

  void _save(Manifest m) {
    Directory(_manifests).createSync(recursive: true);
    final tmp = File('$_manifests/${m.id}.json.new')
      ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m.toJson()));
    tmp.renameSync('$_manifests/${m.id}.json');
  }

  /// Runs a tool, passing its output lines on. Never through a shell.
  Future<void> _run(String tool, List<String> args, Say say,
      {Map<String, String>? extra, String? failed, bool mustSucceed = true}) async {
    final p = await Process.start(tool.startsWith('/') ? env.system(tool) : env.need(tool), args,
        environment: {...env.vars, ...?extra}, includeParentEnvironment: false);
    unawaited(p.stdin.close().catchError((_) {}));
    final last = <String>[];
    Future<void> follow(Stream<List<int>> s) => s
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((l) {
          final line = clean(l, 300);
          if (line.isEmpty) return;
          say(line);
          last.add(line);
          if (last.length > 4) last.removeAt(0);
        });
    // Wine leaves helpers holding the pipes: don't wait for them to close.
    final output = Future.wait([follow(p.stdout), follow(p.stderr)]);
    final code = await p.exitCode;
    await output.timeout(const Duration(seconds: 2), onTimeout: () => const []);
    if (code == 0 || !mustSucceed) return;
    if ((tool == '/usr/bin/pkexec' || tool == helperPath) && (code == 126 || code == 127)) {
      throw Refused('The password prompt was closed, so nothing was installed.');
    }
    throw Refused('${failed ?? '$tool failed'} (exit $code). ${last.join(' ')}'.trim());
  }

  /// Installs a repository package the way Bloomery does: pamac asks for the
  /// password itself. A failure is said in one plain sentence.
  Future<void> installTool(String package, Say say) async {
    final lines = <String>[];
    void heard(String line) {
      // Outside a terminal it says it can't ask there; the desktop asks.
      if (line.contains('textual authentication agent')) return;
      lines.add(line.toLowerCase());
      say(line);
    }

    await _run('pamac', ['install', package, '--no-confirm'], heard, mustSucceed: false);
    // What is there now says more than the exit code.
    final found = await env.run('/usr/bin/pacman', ['-Q', '--', package]);
    if (found.exitCode == 0) return;
    final all = lines.join('\n');
    bool has(List<String> words) => words.any(all.contains);
    if (has(['not authorized', 'authorization failed', 'authentication failed', 'not permitted'])) {
      throw Refused('Nothing was installed: the password was not given.');
    }
    if (has(['could not resolve', "couldn't resolve", 'failed to retrieve', 'failed retrieving', 'failed to download',
      'failed to synchronize', 'network is unreachable', 'timed out'])) {
      throw Refused('The download failed. Check the internet connection and try again.');
    }
    if (has(['unable to lock', 'db.lck'])) throw Refused('Another install is running. Try again when it has finished.');
    throw Refused('Wine was not installed. Try again, or install it in Bloomery.');
  }

  /// The file, copied where nothing else can swap it while we work.
  Future<File> _private(Info info, Directory stage) async {
    final base = info.path.split('/').last.replaceAll(RegExp(r'[^A-Za-z0-9._+-]'), '_');
    final copy = await File(info.path).copy('${stage.path}/f-${base.substring(max(0, base.length - 100))}');
    final r = await env.run('sha256sum', ['--', copy.path], timeout: env.limits.time);
    if (info.sha256.isEmpty || (r.stdout as String).replaceFirst(r'\', '').split(' ').first != info.sha256) {
      throw Refused('The file changed since you looked at it. Open it again.');
    }
    return copy;
  }

  /// A folder for work in progress, outside apps/ so it can't be an app's.
  Directory _staging() {
    Directory('${env.root}/staging').createSync(recursive: true);
    return Directory('${env.root}/staging').createTempSync('s-$pid-');
  }

  Future<Manifest> install(Info shown, Say say, {String choice = 'install'}) async {
    var info = shown;
    if (!info.installable || !info.choices.any((c) => c.id == choice)) {
      throw Refused(info.refusal.isEmpty ? 'This cannot be installed.' : info.refusal);
    }
    if (!validId(info.id)) throw Refused('This package has no usable name.');
    // Whatever has this name already is only replaced when that was asked for.
    final had = find(info.id);
    final windows = info.format == Format.exe || info.format == Format.msi;
    if (choice == 'replace') {
      choice = 'install';
    } else if (had != null && had.sha256 != info.sha256) {
      if (!windows) throw Refused('"${had.name}" is already installed from a different file.');
      info = _beside(info);
    }
    final stage = _staging();
    try {
      say('Checking the file');
      // pacman's copy is made by the helper, as root, from the same hash.
      final file = info.format == Format.arch ? File(info.path) : await _private(info, stage);
      final manifest = switch (info.format) {
        Format.appimage => await _appimage(info, file, say),
        Format.flatpakref || Format.flatpak => await _flatpak(info, file, say),
        Format.arch => await _arch(info, file, say),
        Format.deb || Format.rpm => await _unpack(info, file, stage, say),
        Format.exe || Format.msi => await _wine(info, file, say, choice),
        Format.apk => await _apk(info, file, say),
        _ => throw Refused('This cannot be installed.'),
      };
      var made = Manifest.fromJson({
        ...manifest.toJson(),
        'sha256': info.sha256,
        'origin': info.origin ?? info.path,
        'installedAt': DateTime.now().toIso8601String(),
      });
      if (covers(made.format)) made = _cover(made, info.path, info.signature, had?.boxes ?? const []);
      _save(made);
      say('Done');
      return find(manifest.id)!;
    } finally {
      removeTree(env, stage.path);
    }
  }

  /// The same package under a free id, so both can stay.
  Info _beside(Info info) {
    for (var n = 2; n < 100; n++) {
      final id = '${info.id}-$n';
      final m = find(id);
      if (m != null && m.sha256 != info.sha256) continue;
      if (m == null && Directory(appDir(id)).existsSync()) continue;
      return Info(info.path, info.format, info.fileSize)
        ..id = id
        ..name = m?.name ?? '${info.name} ($n)'
        ..version = info.version
        ..description = info.description
        ..package = info.package
        ..sha256 = info.sha256
        ..origin = info.origin
        ..choices = info.choices;
    }
    throw Refused('There are too many programs of this name already.');
  }

  /// Fills a new folder, then swaps it in for the old one, so a failure leaves
  /// things as they were.
  Future<void> _swap(String id, Future<void> Function(String dir) fill) async {
    final dir = appDir(id), stage = _staging();
    try {
      final fresh = Directory('${stage.path}/new')..createSync();
      await fill(fresh.path);
      Directory(dir).parent.createSync(recursive: true);
      if (Directory(dir).existsSync()) Directory(dir).renameSync('${stage.path}/old');
      fresh.renameSync(dir);
    } finally {
      removeTree(env, stage.path);
    }
  }

  String _writeDesktop(String id, String text) {
    final path = desktopFile(id);
    File(path).parent.createSync(recursive: true);
    File(path).writeAsStringSync(text);
    return path;
  }

  Future<Manifest> _appimage(Info info, File file, Say say) async {
    say('Reading its name and icon');
    // Read again from the private copy, in the box.
    final work = _staging();
    late final Info meta;
    try {
      meta = Info.fromBox(file.path, info.fileSize, await boxed(env, 'analyse', file.path, work.path, const []));
    } finally {
      removeTree(env, work.path);
    }
    if (meta.sha256 != info.sha256) throw Refused('The file changed. Open it again.');
    if (meta.refusal.isNotEmpty) throw Refused(meta.refusal);
    final svg = meta.extra['svg'];
    final iconName = meta.icon != null ? 'icon.png' : (svg != null ? 'icon.svg' : null);
    final dir = appDir(info.id);
    final fuse = env.libDirs.any((d) => File('$d/libfuse.so.2').existsSync());
    // Without FUSE 2 the AppImage unpacks itself to run.
    final runEnv = fuse ? <String, String>{} : {'APPIMAGE_EXTRACT_AND_RUN': '1'};
    // Named for the app: Touchstone shows the file's name when it asks.
    final program = '${_fileName(info.name)}.AppImage';
    final launch = ['$dir/$program'];
    final icon = iconName == null ? null : '$dir/$iconName';
    // Made (and so checked) before anything of an earlier install is touched.
    final text = desktopEntry(
      id: info.id,
      name: info.name,
      comment: info.description,
      exec: [if (!fuse) ...['env', 'APPIMAGE_EXTRACT_AND_RUN=1'], ...launch],
      fieldCode: meta.extra['fieldCode'],
      categories: meta.extra['categories'],
      icon: icon,
    );
    await _swap(info.id, (fresh) async {
      say('Copying');
      await file.copy('$fresh/$program');
      await env.run('chmod', ['755', '--', '$fresh/$program']);
      if (meta.icon != null) {
        File('$fresh/icon.png').writeAsBytesSync(meta.icon!);
      } else if (svg != null) {
        File('$fresh/icon.svg').writeAsStringSync(svg);
      }
    });
    say('Adding it to the launcher');
    final entry = _writeDesktop(info.id, text);
    return Manifest(
        id: info.id,
        format: info.format.name,
        name: info.name,
        version: info.version,
        icon: icon,
        launch: launch,
        env: runEnv,
        files: [entry]);
  }

  Future<List<String>> _flatpaks() async {
    final r = await env.run('flatpak', ['list', '--user', '--app', '--columns=application']);
    return (r.stdout as String).split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  }

  Manifest _system(Info info, String system, String target, {String keep = '', List<String> launch = const []}) =>
      Manifest(
          id: info.id,
          format: info.format.name,
          name: info.name,
          version: info.version,
          system: system,
          target: target,
          keep: keep,
          launch: launch);

  /// The reference Flatpak gets: written from the checked values only.
  String flatpakref(Info info) {
    final x = info.extra;
    return [
      '[Flatpak Ref]',
      'Name=${info.package}',
      'Branch=${x['branch']}',
      'Title=${escapeValue(x['title'] ?? info.package)}',
      'Url=${x['url']}',
      'IsRuntime=false',
      if ((x['gpgKey'] ?? '').isNotEmpty) 'GPGKey=${x['gpgKey']}',
      if ((x['runtimeRepo'] ?? '').isNotEmpty) 'RuntimeRepo=${x['runtimeRepo']}',
      '',
    ].join('\n');
  }

  Future<Manifest> _flatpak(Info info, File file, Say say) async {
    final before = (await _flatpaks()).toSet();
    final had = before.contains(info.package);
    final mine = find(info.id)?.removable ?? false;
    var source = file.path;
    if (info.format == Format.flatpakref) {
      source = '${file.parent.path}/checked.flatpakref';
      File(source).writeAsStringSync(flatpakref(info));
    }
    await _run(
        'flatpak',
        [
          'install',
          '--user',
          '--noninteractive',
          '-y',
          info.format == Format.flatpakref ? '--from' : '--bundle',
          '--',
          source,
        ],
        say,
        failed: 'Flatpak could not install it');
    final after = (await _flatpaks()).toSet();
    // Whatever else appeared may be someone's own install made just now: it is
    // reported, never taken out.
    final other = after.difference(before).where((a) => a != info.package && appIdPattern.hasMatch(a)).join(', ');
    const check = 'Nothing was removed: check with "flatpak list", and remove with "flatpak uninstall" what you did not want.';
    if (!after.contains(info.package)) {
      throw Refused('Flatpak did not install ${info.package}.${other.isEmpty ? '' : ' Instead there is now $other.'} $check');
    }
    if (other.isNotEmpty) say('Note: $other also appeared while installing. $check');
    return _system(info, 'flatpak', info.package,
        keep: had && !mine ? 'It was installed before Smelter touched it.' : '',
        launch: ['flatpak', 'run', '--user', info.package]);
  }

  Future<void> _root(List<String> args, Say say, String failed) async {
    say('Waiting for your password');
    await _run('/usr/bin/pkexec', [helperPath, ...args], say, failed: failed);
  }

  /// The helper opens the file as you, then asks pkexec to run it with that as
  /// its input: no path goes on the command line the prompt shows.
  Future<void> _sendToRoot(Info info, File file, Say say) async {
    say('Waiting for your password');
    await _run(helperPath, ['send', info.package, info.sha256, file.absolute.path], say, failed: 'pacman could not install it');
  }

  Future<Manifest> _arch(Info info, File file, Say say) async {
    final old = await installedVersion(env, info.package);
    final mine = find(info.id)?.removable ?? false;
    await _sendToRoot(info, file, say);
    return _system(info, 'pacman', info.package,
        keep: old != null && !mine ? 'It replaced version $old, which was already installed.' : '',
        launch: await _packageLauncher(info.package));
  }

  /// The command of a system package's desktop entry, if it has one.
  Future<List<String>> _packageLauncher(String package) async {
    final r = await env.run('/usr/bin/pacman', ['-Qlq', '--', package]);
    for (final path in (r.stdout as String).split('\n')) {
      if (!path.startsWith('/usr/share/applications/') || !path.endsWith('.desktop')) continue;
      try {
        final k = parseDesktop(File(path).readAsStringSync());
        final words = splitExec(k['Exec'] ?? '').where((w) => !w.startsWith('%')).toList();
        if (k['NoDisplay'] != 'true' && words.isNotEmpty) return words;
      } catch (_) {}
    }
    return const [];
  }

  /// The box writes the files into a staging folder; what came out is checked
  /// again before it goes anywhere.
  Future<Manifest> _unpack(Info info, File file, Directory stage, Say say) async {
    say('Unpacking');
    final work = _staging();
    late final Object? answer;
    final dir = appDir(info.id);
    late final String exec, launcherText;
    String? icon, comment, categories, fieldCode;
    var args = <String>[], left = <String>[];
    try {
      answer = await boxed(env, 'unpack', file.path, work.path, [info.format.name, info.package]);
      Never bad([String? why]) => throw Refused(why ?? 'It could not be unpacked safely.');
      if (answer is! Map) bad();
      if (answer['refusal'] is String) bad(clean(answer['refusal'] as String, 500));
      final out = '${work.path}/out';
      if (FileSystemEntity.typeSync(out, followLinks: false) != FileSystemEntityType.directory) bad();
      checkOutput(out);
      String inside(Object? v) {
        if (v is! String || safePath(v) != v) bad();
        final real = File('$out/$v').resolveSymbolicLinksSync();
        if (!real.startsWith('${Directory(out).resolveSymbolicLinksSync()}/')) bad();
        return v;
      }

      exec = inside(answer['exec']);
      if (answer['icon'] != null) icon = _usableIcon(out, inside(answer['icon']));
      String? text(String key) => answer is Map && answer[key] is String ? clean(answer[key] as String, 500) : null;
      comment = text('comment');
      categories = text('categories');
      fieldCode = text('fieldCode');
      final list = answer['args'];
      if (list is! List || list.length > 32) bad();
      args = [for (final a in list) a is String && a.length < 1000 ? a : bad()];
      final gone = answer['left'];
      left = [for (final top in ['etc', 'var']) if (gone is List && gone.contains(top)) top];
      // Made (and so checked) before anything of an earlier install is touched.
      launcherText = desktopEntry(
        id: info.id,
        name: info.name,
        comment: comment ?? info.description,
        exec: ['$dir/root/$exec', ...args],
        fieldCode: fieldCode,
        categories: categories,
        icon: icon == null ? null : '$dir/root/$icon',
      );
      await _swap(info.id, (fresh) async => Directory(out).renameSync('$fresh/root'));
    } finally {
      removeTree(env, work.path);
    }
    say('Adding it to the launcher');
    final launch = ['$dir/root/$exec', ...args];
    final iconPath = icon == null ? null : '$dir/root/$icon';
    final entry = _writeDesktop(info.id, launcherText);
    return Manifest(
        id: info.id,
        format: info.format.name,
        name: info.name,
        version: info.version,
        icon: iconPath,
        launch: launch,
        files: [entry],
        about: {'left': left.join(',')});
  }

  /// [path] in [out] if it is a picture that is safe to show, else null.
  String? _usableIcon(String out, String path) {
    final f = File('$out/$path');
    if (f.statSync().type != FileSystemEntityType.file || f.lengthSync() > 2 << 20) return null;
    final bytes = f.readAsBytesSync();
    final ok = path.endsWith('.png') ? smallPng(bytes) : path.endsWith('.svg') && safeSvg(bytes);
    return ok ? path : null;
  }

  /// Programs an installer left in the prefix (not Wine's own, not helpers).
  Map<String, int> _programs(String prefix) {
    final out = <String, int>{};
    void walk(Directory d, int depth) {
      for (final e in d.listSync(followLinks: false)) {
        final name = e.path.split('/').last.toLowerCase();
        if (e is Directory && depth < 6 && name != 'windows') walk(e, depth + 1);
        if (e is File &&
            name.endsWith('.exe') &&
            !RegExp(r'unins|setup|install|update|crash|helper|redist|iexplore|wmplayer|wordpad').hasMatch(name)) {
          out[e.path] = e.lengthSync();
        }
      }
    }

    final drive = Directory('$prefix/drive_c');
    if (drive.existsSync()) walk(drive, 0);
    return out;
  }

  Future<Manifest> _wine(Info info, File file, Say say, String choice) async {
    final dir = appDir(info.id), prefix = '$dir/prefix';
    final existed = Directory(prefix).existsSync();
    Directory(prefix).createSync(recursive: true);
    // No menu entries or file associations of Wine's own: they would not be
    // ours to remove.
    final wine = {'WINEPREFIX': prefix, 'WINEDLLOVERRIDES': 'winemenubuilder.exe=d'};
    try {
      say('Preparing a Wine folder (this can take a minute)');
      await _run('wine', ['wineboot', '-i'], say, extra: wine, mustSucceed: false);
      String program;
      if (choice == 'portable') {
        final to = Directory('$prefix/drive_c/Program Files/${info.id}')..createSync(recursive: true);
        final name = info.path.split('/').last.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_');
        program = '${to.path}/${name.toLowerCase().endsWith('.exe') ? name : '$name.exe'}';
        say('Copying the program');
        await file.copy(program);
      } else {
        final before = _programs(prefix);
        say('Running the installer: follow its windows');
        await _run('wine', ['start', '/wait', '/unix', file.path], say,
            extra: wine, failed: 'The installer stopped with an error');
        final all = _programs(prefix);
        final fresh = all.keys.where((p) => !before.containsKey(p)).toList();
        final candidates = fresh.isNotEmpty ? fresh : (existed ? all.keys.toList() : <String>[]);
        if (candidates.isEmpty) {
          throw Refused('The installer finished without adding a program. '
              'If this is a program that needs no installing, use "Add as a program".');
        }
        candidates.sort((a, b) => all[b]!.compareTo(all[a]!));
        program = candidates.first;
      }
      final launch = ['wine', 'start', '/unix', program];
      say('Adding it to the launcher');
      final entry = _writeDesktop(
          info.id,
          desktopEntry(
            id: info.id,
            name: info.name,
            comment: info.description,
            exec: ['env', for (final e in wine.entries) '${e.key}=${e.value}', ...launch],
          ));
      return Manifest(
          id: info.id,
          format: info.format.name,
          name: info.name,
          version: info.version,
          launch: launch,
          env: wine,
          files: [entry]);
    } catch (_) {
      if (!existed) removeTree(env, dir);
      rethrow;
    }
  }

  Future<Manifest> _apk(Info info, File file, Say say) async {
    final r = await env.run('waydroid', ['app', 'list']);
    final had = (r.stdout as String).split('\n').any((l) => l.trim() == 'packageName: ${info.package}');
    final mine = find(info.id)?.removable ?? false;
    say('Handing it to Waydroid');
    await _run('waydroid', ['app', 'install', '--', file.path], say, failed: 'Waydroid could not install it');
    return _system(info, 'waydroid', info.package,
        keep: had && !mine ? 'It was installed before Smelter touched it.' : '',
        launch: ['waydroid', 'app', 'launch', info.package]);
  }

  /// Installs the same app from a better source (Arch or Flathub).
  Future<Manifest> installAlternative(Info info, Alternative a, Say say) async {
    final id = '${a.kind}-${slug(a.name)}';
    final Manifest m;
    if (a.kind == 'repo') {
      final old = await installedVersion(env, a.name);
      if (!pacmanName.hasMatch(a.name)) throw Refused('That is not a package name.');
      await _root(['repo', a.name], say, 'pacman could not install it');
      m = Manifest(
          id: id,
          format: 'repo',
          name: a.name,
          version: a.version,
          system: 'pacman',
          target: a.name,
          keep: old == null ? '' : 'It was installed before Smelter touched it.',
          launch: await _packageLauncher(a.name));
    } else if (a.kind == 'flatpak') {
      final had = (await _flatpaks()).contains(a.name);
      await _run('flatpak', ['install', '--user', '--noninteractive', '-y', '--', 'flathub', a.name], say,
          failed: 'Flatpak could not install it');
      m = Manifest(
          id: id,
          format: 'flatpakref',
          name: info.name,
          version: a.version,
          system: 'flatpak',
          target: a.name,
          keep: had ? 'It was installed before Smelter touched it.' : '',
          launch: ['flatpak', 'run', '--user', a.name]);
    } else {
      throw Refused('AUR packages are built from a recipe you should read first. '
          'Install it with your AUR helper, for example: yay -S ${a.name}');
    }
    _save(m);
    say('Done');
    return m;
  }

  // --- Touchstone

  static String _fileName(String name) {
    final t = name.replaceAll(RegExp(r'[^A-Za-z0-9 _-]+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();
    final cut = t.length > 40 ? t.substring(0, 40).trim() : t;
    return cut.isEmpty || cut.startsWith('-') ? 'app' : cut;
  }

  /// Marks [m] as not decided, and makes its menu entry ask.
  Manifest _cover(Manifest m, String path, String signature, List<String> boxes) {
    final entry = File(desktopFile(m.id));
    final old = parseDesktop(entry.readAsStringSync());
    final field = splitExec(old['Exec'] ?? '').where(fieldCodes.contains).firstOrNull ?? '';
    final file = File(path);
    final stat = file.existsSync() ? file.statSync() : null;
    final from = m.origin.startsWith(RegExp('https?://')) ? m.origin : '';
    final covered = m.copyWith(access: '', boxes: boxes, about: {
      'path': path,
      'from': from,
      'size': '${stat?.size ?? 0}',
      'date': (stat?.modified ?? DateTime.now()).toIso8601String(),
      'signed': signature.startsWith('Carries a signature') ? 'yes' : '',
      'field': field,
      if (m.format != 'appimage') 'wont': _wont(m).join(','),
    });
    _entry(covered);
    return covered;
  }

  /// What of an unpacked package will be missing or out of reach, for the
  /// sheet: 'etc', 'var', 'multiarch', or 'unknown' when an earlier Smelter
  /// unpacked it and did not record what it left out. Setuid programs are
  /// refused at install, so there are none.
  List<String> _wont(Manifest m) {
    final left = m.about['left'];
    bool libraries(String arch) {
      final dir = '${appDir(m.id)}/root/usr/lib/$arch-linux-gnu';
      // By name only: nothing of the package is read here.
      return FileSystemEntity.typeSync(dir, followLinks: false) == FileSystemEntityType.directory &&
          Directory(dir).listSync(followLinks: false).any((e) => e.path.split('/').last.contains('.so'));
    }

    return [
      if (left == null) 'unknown' else ...left.split(',').where((w) => w == 'etc' || w == 'var'),
      if (libraries('x86_64') || libraries('i386')) 'multiarch',
    ];
  }

  /// Writes the menu entry [m]'s decision calls for, keeping the rest of it.
  void _entry(Manifest m) {
    final path = desktopFile(m.id);
    final old = parseDesktop(File(path).readAsStringSync());
    final decided = m.access != '';
    final text = desktopEntry(
      id: m.id,
      name: old['Name'] ?? m.name,
      comment: old['Comment'],
      icon: old['Icon'],
      categories: old['Categories'],
      fieldCode: decided ? m.about['field'] : null,
      exec: decided
          ? [
              if (m.env['APPIMAGE_EXTRACT_AND_RUN'] == '1') ...['env', 'APPIMAGE_EXTRACT_AND_RUN=1'],
              ..._boxed(m),
            ]
          : ['/usr/bin/smelter', '--open', m.id],
    );
    File('$path.new').writeAsStringSync(text);
    File('$path.new').renameSync(path);
  }

  List<String> _boxed(Manifest m) => [touchstonePath, 'run', m.launch.first, '--', ...m.launch.skip(1)];

  /// Only a program in this install's own folder is ever started or decided on.
  bool _ownProgram(Manifest m) =>
      m.launch.isNotEmpty && m.launch.first.startsWith('${appDir(m.id)}/') && !m.launch.first.contains('/../');

  /// Entries written before Touchstone started apps directly. They now ask
  /// first. Left alone where Touchstone is not installed: they would stop
  /// working, with nothing to put them in.
  void _migrate() {
    if (!env.has(touchstonePath)) return;
    for (final m in installed(env)) {
      if (m.access != null || !covers(m.format) || !_ownProgram(m)) continue;
      if (FileSystemEntity.typeSync(desktopFile(m.id), followLinks: false) != FileSystemEntityType.file) continue;
      try {
        // The download itself may be long gone; the installed program tells
        // its size.
        final covered = _cover(m, m.launch.first, '', const []);
        final was = m.origin.startsWith('/') ? m.origin : '';
        _save(covered.copyWith(about: {...covered.about, 'path': was, 'date': m.installedAt}));
      } on FileSystemException {
        // Tried again the next time.
      }
    }
  }

  /// The id Touchstone will know this program by.
  Future<String> _boxId(Manifest m) async {
    if (!env.has(touchstonePath)) throw Refused(touchstoneMissing);
    if (!_ownProgram(m)) throw Refused('The record of this install is damaged.');
    final r = await env.run(touchstonePath, ['id', m.launch.first], timeout: env.limits.time);
    final id = (r.stdout as String).trim();
    if (r.exitCode != 0 || !boxIdPattern.hasMatch(id)) {
      throw Refused('Touchstone cannot identify this program, so it was not started.');
    }
    return id;
  }

  /// Throws unless the sheet can be acted on.
  Future<void> ready(Manifest m) async {
    await _boxId(m);
    final broker = await connect(env);
    try {
      await broker.apps();
    } finally {
      broker.close();
    }
  }

  /// Records what the user chose. Full access needs [password], which is wiped
  /// here whatever happens. [give] is from [startingPermissions].
  Future<Manifest> decide(Manifest m,
      {required bool full, Set<String> give = const {}, String folder = 'documents', Uint8List? password}) async {
    try {
      if (!full && !boxable(m)) throw Refused('This cannot be put in a box.');
      final app = await _boxId(m);
      final broker = await connect(env);
      try {
        final record = (await broker.apps())[app];
        if (full) {
          // The broker checks the password for anything not from a package
          // manager, which nothing Smelter starts is.
          await broker.setKind(app, 'full', password);
        } else {
          if (record?.kind == 'full') await broker.setKind(app, 'contained', null);
          for (final p in startingPermissions) {
            final name = p == 'files' ? 'files:$folder' : p;
            if (give.contains(p)) {
              await broker.set(app, name, 'always');
            } else if (record?.grants.containsKey(name) ?? false) {
              await broker.set(app, name, 'ask');
            }
          }
        }
      } finally {
        broker.close();
      }
      final decided = m.copyWith(access: full ? 'full' : 'contained', boxes: {...m.boxes, app}.toList());
      _save(decided);
      _entry(decided);
      return decided;
    } finally {
      password?.fillRange(0, password.length, 0);
    }
  }

  String get _boxHomes => '${env.dataHome}/touchstone/homes';

  /// Has the broker forget everything about [m], so that installing the same
  /// file again starts from nothing. Answers with the box folders it left.
  /// Throws, with nothing forgotten or removed, while it runs.
  Future<List<Leftover>> _forget(Manifest m, Say say) async {
    if (m.boxes.isEmpty) return const [];
    final apps = <String>{};
    try {
      // As the program is now: it may have changed since it was decided, and
      // it is the one most likely to be running.
      apps.add(await _boxId(m));
    } on Refused {
      // The ones on record, then.
    }
    apps.addAll(m.boxes.reversed.where(boxIdPattern.hasMatch));
    // The same program installed twice is one app to the broker, and the other
    // install still has it.
    apps.removeAll([
      for (final other in installed(env))
        if (other.id != m.id) ...other.boxes,
    ]);
    if (apps.isEmpty) return const [];

    final left = <Leftover>[];
    Broker? broker;
    try {
      broker = await connect(env);
      for (final app in apps) {
        final kept = await broker.forget(app);
        if (kept == null) continue;
        final home = Leftover(m.name, app, '$_boxHomes/$app');
        // Only the very folder that should be there is ever offered.
        if (kept.replaceAll(RegExp('/+'), '/') == home.path.replaceAll(RegExp('/+'), '/') && _isBoxHome(home)) {
          left.add(home);
        } else {
          say('Note: Touchstone kept files for it at ${clean(kept, 300)}. Smelter leaves that alone.');
        }
      }
    } on AppRunning {
      throw Refused('Close ${m.name} first');
    } on Refused {
      say('Note: Touchstone did not answer Smelter, so the permissions stayed: what you allowed is still '
          'remembered for this exact file.');
      for (final app in apps) {
        final path = '$_boxHomes/$app';
        if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
          say('Note: the files from its box are still in $path.');
        }
      }
    } finally {
      broker?.close();
    }
    return left;
  }

  /// A real folder, named for an app, directly in Touchstone's homes folder.
  bool _isBoxHome(Leftover l) =>
      boxIdPattern.hasMatch(l.app) &&
      l.path == '$_boxHomes/${l.app}' &&
      FileSystemEntity.typeSync(l.path, followLinks: false) == FileSystemEntityType.directory;

  /// Deletes a removed app's box folder, checked again as it is now.
  void deleteLeftover(Leftover l) {
    if (!_isBoxHome(l) || installed(env).any((m) => m.boxes.contains(l.app))) {
      throw Refused('That folder is no longer one Smelter may delete. Nothing was deleted.');
    }
    removeTree(env, l.path);
  }

  /// Removes it and moves the file it came from to the trash, if that is still
  /// the same file. Says what became of both.
  Future<String> trash(Manifest m, Say say, {void Function(Leftover)? left}) async {
    final path = m.about['path'] ?? '';
    await remove(m.id, say, left: left);
    final gone = '${m.name} was removed.';
    if (!path.startsWith('/') || FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) {
      return gone;
    }
    try {
      if (await sha256Of(env, path) != m.sha256) return '$gone The file at $path has changed, so it was left there.';
      final trash = '${env.dataHome}/Trash';
      Directory('$trash/files').createSync(recursive: true);
      Directory('$trash/info').createSync(recursive: true);
      final base = path.split('/').last;
      var name = base;
      for (var n = 2;
          FileSystemEntity.typeSync('$trash/files/$name', followLinks: false) != FileSystemEntityType.notFound ||
              File('$trash/info/$name.trashinfo').existsSync();
          n++) {
        name = '$n-$base';
      }
      final info = File('$trash/info/$name.trashinfo')
        ..writeAsStringSync('[Trash Info]\nPath=${Uri(path: path).path}\n'
            'DeletionDate=${DateTime.now().toIso8601String().substring(0, 19)}\n');
      try {
        File(path).renameSync('$trash/files/$name');
      } on FileSystemException {
        info.deleteSync();
        rethrow;
      }
      return '$gone The downloaded file is in the trash.';
    } on FileSystemException {
      return '$gone The downloaded file could not be moved to the trash; it is still at $path.';
    }
  }

  /// Starts an installed app, on its own.
  Future<void> open(Manifest m) async {
    if (m.launch.isEmpty) throw Refused('It has nothing to open. Look for it in the launcher.');
    var command = m.launch;
    if (m.access != null) {
      if (m.access == '') throw Undecided();
      final app = await _boxId(m);
      final broker = await connect(env);
      try {
        // Full access taken back since, or a program that has changed: ask
        // again rather than show access it does not have.
        if (m.access == 'full' && (await broker.apps())[app]?.kind != 'full') throw Undecided();
      } finally {
        broker.close();
      }
      command = [env.system(touchstonePath), ..._boxed(m).skip(1)];
    }
    var program = command.first;
    if (!program.startsWith('/')) program = env.need(program);
    await Process.start(program, command.sublist(1),
        environment: {...env.vars, ...m.env}, includeParentEnvironment: false, mode: ProcessStartMode.detached);
  }

  /// Removes what installing added. Documents and settings the app made stay,
  /// unless [deleteData]. A box folder that stays is told to [left].
  Future<void> remove(String id, Say say, {bool deleteData = false, void Function(Leftover)? left}) async {
    if (!validId(id)) throw Refused('No such install.');
    final m = find(id) ?? (throw Refused('Smelter has not installed "${clean(id, 80)}".'));
    if (!m.removable) throw Refused('Smelter will not remove it. ${m.keep}');
    // Before anything is taken out: a running app stops all of it.
    final folders = await _forget(m, say);
    final target = m.target;
    if (m.system != null) {
      if (target == null || !RegExp(r'^[A-Za-z0-9@_+][A-Za-z0-9@._+-]*$').hasMatch(target)) {
        throw Refused('The record of this install is damaged.');
      }
      if (m.system == 'pacman') {
        await _root(['remove', target], say, 'pacman could not remove it');
      } else if (m.system == 'flatpak') {
        await _run('flatpak', ['uninstall', '--user', '--noninteractive', '-y', if (deleteData) '--delete-data', '--', target], say,
            failed: 'Flatpak could not remove it');
      } else if (m.system == 'waydroid') {
        await _run('waydroid', ['app', 'remove', '--', target], say, failed: 'Waydroid could not remove it');
      }
    }
    // Only ever our own launcher entry and our own folder, whatever the
    // record says.
    if (m.files.contains(desktopFile(id))) {
      final f = File(desktopFile(id));
      if (f.existsSync()) f.deleteSync();
    }
    final dir = appDir(id);
    if (FileSystemEntity.typeSync(dir, followLinks: false) == FileSystemEntityType.directory) {
      final users = Directory('$dir/prefix/drive_c/users');
      if (!deleteData && users.existsSync()) {
        final kept = '${env.root}/kept/$id-${DateTime.now().millisecondsSinceEpoch}';
        Directory(kept).parent.createSync(recursive: true);
        users.renameSync(kept);
        say('Your files from it are kept in $kept');
      }
      removeTree(env, dir);
    }
    File('$_manifests/$id.json').deleteSync();
    for (final folder in folders) {
      if (deleteData) {
        deleteLeftover(folder);
      } else {
        say('Your files from its box were kept in ${folder.path}.');
        left?.call(folder);
      }
    }
    say('Removed');
  }
}

/// Nothing in an unpacked tree may be other than a plain file, folder or a
/// link that stays inside, and nothing setuid.
void checkOutput(String root) {
  Never bad() => throw Refused('It could not be unpacked safely.');
  for (final e in Directory(root).listSync(recursive: true, followLinks: false)) {
    if (e is Link) {
      _staysInside(root, e.path.substring(root.length + 1));
    } else {
      final stat = e.statSync();
      if (stat.type != FileSystemEntityType.file && stat.type != FileSystemEntityType.directory) bad();
      if (stat.mode & 0xc00 != 0) bad();
    }
  }
}

/// Follows the link at [path] one part at a time, as the kernel would, without
/// leaving [root]. A part that does not exist yet could later be anything, so
/// no ".." may follow it.
void _staysInside(String root, String path) {
  Never bad() => throw Refused('It could not be unpacked safely.');
  final done = path.split('/');
  var todo = [done.removeLast()];
  var missing = false, hops = 0;
  while (todo.isNotEmpty) {
    final part = todo.removeAt(0);
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (missing || done.isEmpty) bad();
      done.removeLast();
      continue;
    }
    done.add(part);
    if (missing) continue;
    final at = '$root/${done.join('/')}';
    final type = FileSystemEntity.typeSync(at, followLinks: false);
    if (type == FileSystemEntityType.notFound) missing = true;
    if (type != FileSystemEntityType.link) continue;
    final target = Link(at).targetSync();
    if (++hops > 40 || target.startsWith('/')) bad();
    done.removeLast();
    todo = [...target.split('/'), ...todo];
    if (todo.length > 4 * maxDepth) bad();
  }
}
