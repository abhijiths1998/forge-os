// What a file is and what Smelter would do with it, seen from outside the box:
// the box reads the file; this side checks its answer and asks the system about
// the package by name only.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'base.dart';
import 'box.dart';
import 'info.dart';
import 'manifest.dart';

export 'info.dart';

/// Runs `smelter-cli boxed MODE` on [file] and returns its JSON.
Future<Object?> boxed(Env env, String mode, String file, String work, List<String> more) async {
  final l = env.limits;
  final r = await runBox(
      env,
      [
        '/smelter-cli',
        'boxed',
        mode,
        jsonEncode({
          'name': file.split('/').last,
          'libDirs': env.libDirs,
          'maxTotal': l.maxTotal,
          'maxFiles': l.maxFiles,
          'maxRatio': l.maxRatio,
          'ratioFloor': l.ratioFloor,
          'seconds': l.time.inSeconds,
          'more': more,
        }),
      ],
      file: file,
      work: work);
  try {
    if (r.code == 0) {
      final answer = jsonDecode(utf8.decode(r.out));
      if (answer is Map && answer['short'] == true) throw readerFailed(r, shortage: true);
      return answer;
    }
  } on FormatException {
    // Falls through: not an answer.
  }
  final failed = readerFailed(r);
  stderr.writeln('smelter: reader failed: ${failed.detail}');
  throw failed;
}

/// Why the reader gave no answer, blaming the file no more than can be shown.
ReaderFailed readerFailed(BoxResult r, {bool shortage = false}) {
  // Below zero the box itself was killed; bwrap passes a signal inside on as
  // 128 and up.
  final signal = r.code < 0 ? -r.code : (r.code > 128 && r.code < 128 + 65 ? r.code - 128 : 0);
  final tail = r.err.length > 600 ? r.err.substring(r.err.length - 600) : r.err;
  final detail = '${signal != 0 ? 'signal $signal' : 'exit ${r.code}'}, ${r.out.length} bytes of answer, '
      'stderr: ${clean(tail, 600)}';
  // What the sandbox's starters and the Dart runtime say when the system will
  // not give them a process, a thread or memory.
  final starter = RegExp(r'^(?:bwrap|smelter-box|prlimit|systemd-run|Failed to \S.*scope)\b').hasMatch(r.err);
  final short = shortage ||
      (r.code != 0 &&
          (starter || signal == 6 || r.code == 255) &&
          RegExp(r'Resource temporarily unavailable|Cannot allocate memory|Out of [Mm]emory|OutOfMemory|'
                  r'errno ?= ?(?:11|12)\b|Could not start thread|Failed to (?:start|create) thread')
              .hasMatch(r.err));
  final String reason;
  if (short) {
    reason = shortOfResources;
  } else if (starter) {
    reason = 'Smelter\'s sandbox could not be started, so the file was not read. Try again.';
  } else if (signal == 9 || signal == 15) {
    reason = stoppedEarly;
  } else if (signal == 24) {
    reason = 'Reading it used more processor time than Smelter allows, so it was stopped.';
  } else {
    reason = 'The file could not be read safely: its reader stopped unexpectedly. '
        'The file may be damaged, or made to break things.';
  }
  return ReaderFailed(reason, detail);
}

Future<Info> inspect(String path, Env env) async {
  final file = File(path).absolute;
  final stat = file.statSync();
  if (stat.type != FileSystemEntityType.file) throw Refused('That is not a file.');
  final stage = env.stage();
  late final Info info;
  try {
    info = Info.fromBox(file.path, stat.size, await boxed(env, 'analyse', file.path, stage.path, const []));
  } finally {
    removeTree(env, stage.path);
  }
  final origin = await env.run('getfattr', ['--only-values', '-n', 'user.xdg.origin.url', '--', file.path]);
  if (origin.exitCode == 0) info.origin = clean(origin.stdout as String, 500);
  info.id = '${info.format.name}-${slug(info.package.isNotEmpty ? info.package : info.name)}';
  await _decide(info, env);
  _compare(info, env);
  return info;
}

/// Offered when a Windows program is opened and there is no Wine.
const winePackage = 'wine-staging';

/// What can be done with it on this system.
Future<void> _decide(Info info, Env env) async {
  final foreign = info.format == Format.deb || info.format == Format.rpm;
  if (foreign && info.package.isNotEmpty) info.alternatives = await alternatives(env, info.package, info.name);
  if (info.format == Format.arch) await _relations(info, env);
  if (info.refusal.isNotEmpty) return;
  void need(String tool, String reason) {
    if (env.which(tool) == null) throw Refused(reason);
  }

  const install = 'install';
  try {
    switch (info.format) {
      case Format.appimage:
        info.steps = [
          'Copy the AppImage into your own applications folder.',
          'Add it to the launcher, with its icon.',
          'Nothing is installed for other users, and no password is needed.',
          'Before it first starts, you decide what it may do.',
        ];
        info.warnings.add('Nobody has checked this program. Keep it contained unless it cannot work that way.');
        info.choices = [Choice(install, 'Install')];
      case Format.flatpakref:
        need('flatpak', 'Flatpak is not installed. Install the flatpak package first.');
        final runtime = info.extra['runtimeRepo'] ?? '';
        info.steps = [
          'Add a new software source (remote) for your user: ${info.extra['url']}',
          if (runtime.isNotEmpty) 'It may also add the runtime source it names: $runtime',
          'Download and install ${info.package} with Flatpak, for your user only.',
        ];
        info.warnings.add('The new source can later offer updates. It downloads from the internet.');
        info.choices = [Choice(install, 'Install')];
      case Format.flatpak:
        need('flatpak', 'Flatpak is not installed. Install the flatpak package first.');
        final url = info.extra['url'] ?? '', runtimes = info.extra['runtimeRepo'] ?? '';
        info.steps = [
          if (url.isNotEmpty) 'Add a new software source (remote) for your user: $url',
          if (runtimes.isNotEmpty) 'It may also add the runtime source it names: $runtimes',
          'Install ${info.package} from this file with Flatpak, for your user only.',
        ];
        info.warnings.add('It may download a runtime it needs.');
        if (url.isNotEmpty) info.warnings.add('The new source can later offer updates. It downloads from the internet.');
        info.choices = [Choice(install, 'Install')];
      case Format.arch:
        if (!env.has('/usr/bin/pacman') || !env.has('/usr/bin/pkexec')) {
          throw Refused('Installing this needs pacman and pkexec.');
        }
        info.signature = await _signature(env, info.path);
        final old = await installedVersion(env, info.package);
        info.steps = [
          if (old != null) 'Replace version $old of ${info.package}, already installed.',
          'Ask for your password.',
          'Install with pacman, for every user of this computer. It fetches any dependencies from the repositories.',
        ];
        info.warnings.add('Only install system packages from people you trust: they can change anything.');
        info.choices = [Choice(install, old == null ? 'Install' : 'Replace')];
      case Format.deb || Format.rpm:
        final scripts = info.extra['scripts'] == 'yes';
        info.steps = [
          'Unpack its program files into your own applications folder, not into the system.',
          'Add it to the launcher.',
          'No password is needed.',
          'Before it first starts, you decide what it may do.',
          if (scripts) 'Its setup scripts will not be run.',
        ];
        info.warnings.add('Built for another kind of Linux: it may not work.');
        info.choices = [Choice(install, info.alternatives.isEmpty ? 'Install' : 'Unpack this file anyway')];
      case Format.exe || Format.msi:
        info.warnings.add('A Windows program can read and change your files. Wine is not a sandbox. '
            'Only continue if you trust where this came from. It is not put in a box.');
        if (env.which('wine') == null) {
          // The same Wine the Gaming group brings, so the two never clash.
          if (env.which('pamac') != null) info.needs = winePackage;
          throw Refused('This Windows program needs Wine, which is not installed.');
        }
        info.steps = [
          'Make a separate Wine folder just for this program.',
          'Run it there. An installer shows its own windows: follow them.',
          'Add the installed program to the launcher.',
        ];
        info.choices = [
          Choice(install, 'Run installer'),
          if (info.format == Format.exe) Choice('portable', 'Add as a program (no installer)'),
        ];
      case Format.apk:
        need(
            'waydroid',
            'Android apps need Waydroid, which is not installed. Install the waydroid package, '
                'run "sudo waydroid init" once, start a session, then open this file again. '
                'Waydroid also needs a kernel with Android binder support.');
        final status = await env.run('waydroid', ['status']);
        final out = '${status.stdout}${status.stderr}';
        if (status.exitCode != 0 || out.contains('not initialized')) {
          throw Refused('Waydroid is installed but not set up. Run "sudo waydroid init" once, then open this file again.');
        }
        info.steps = [
          'Hand the app to Waydroid, which installs it in its Android system.',
          'Waydroid adds it to the launcher itself.',
        ];
        info.warnings.add(
            'It runs in Waydroid\'s Android system, under Android\'s own permissions. Touchstone does not control it.');
        if (!RegExp(r'Session:\s*RUNNING').hasMatch(out)) {
          info.warnings.add('No Waydroid session is running: start Waydroid before installing.');
        }
        info.choices = [Choice(install, 'Install')];
      case Format.dmg || Format.macpkg || Format.unknown:
        break;
    }
  } on Refused catch (e) {
    info.refusal = e.reason;
    info.choices = [];
  }
}

/// What pacman will do about a signature, said no more strongly than is so:
/// nothing has been checked yet.
Future<String> _signature(Env env, String path) async {
  final sig = '$path.sig';
  if (FileSystemEntity.typeSync(sig, followLinks: false) == FileSystemEntityType.notFound) {
    return 'Not signed: there is no signature file beside it.';
  }
  Never unreadable() => throw Refused(
      'There is a signature file beside it that cannot be read (or is a link), so it cannot be checked. Smelter will not install it.');
  if (FileSystemEntity.typeSync(sig, followLinks: false) != FileSystemEntityType.file) unreadable();
  try {
    final f = File(sig).openSync();
    final length = f.lengthSync();
    f.closeSync();
    if (length == 0 || length > 64 << 10) unreadable();
  } on FileSystemException {
    unreadable();
  }
  final level = await env.run('/usr/bin/pacman-conf', ['LocalFileSigLevel']);
  if (level.exitCode != 0) return 'A signature file is beside it. Smelter cannot tell whether pacman will check it.';
  if ((level.stdout as String).contains('PackageNever')) {
    return 'A signature file is beside it, but pacman on this computer is set not to check it.';
  }
  return 'A signature file is beside it, not checked yet: pacman checks it when installing, and stops if the check fails.';
}

const _systemPackages = {
  'base', 'filesystem', 'glibc', 'gcc-libs', 'bash', 'coreutils', 'util-linux', 'sudo', 'shadow', 'pam', 'polkit',
  'pacman', 'archlinux-keyring', 'gnupg', 'openssl', 'ca-certificates', 'systemd', 'systemd-libs', 'dbus', 'linux',
  'linux-lts', 'linux-zen', 'linux-hardened', 'linux-firmware', 'mkinitcpio', 'grub', 'mesa', 'networkmanager',
};

/// What the package says it stands in for or pushes out, system packages
/// first.
Future<void> _relations(Info info, Env env) async {
  final first = <String>[], later = <String>[];
  for (final (key, system, other) in const [
    ('replaces', 'Says it replaces a part of the system, so an update may swap it in', 'Says it replaces'),
    ('conflicts', 'Cannot be installed next to a part of the system', 'Cannot be installed next to'),
    ('provides', 'Stands in for a part of the system', 'Stands in for'),
  ]) {
    final names = (info.extra[key] ?? '').split(' ').where(pacmanName.hasMatch).toList();
    final important = <String>[], rest = <String>[];
    for (var i = 0; i < names.length; i++) {
      final n = names[i];
      // Asking about hundreds would take long; the known ones are always found.
      final isSystem = _systemPackages.contains(n) || (i < 40 && await installedVersion(env, n) != null);
      (isSystem ? important : rest).add(n);
    }
    if (important.isNotEmpty) first.add(clean('$system: ${important.join(', ')}', 490));
    if (rest.isNotEmpty) later.add(clean('$other: ${rest.join(', ')}', 490));
  }
  info.powers = [...first, ...info.powers, ...later].take(60).toList();
}

/// A different file that calls itself the same is not an update until you say
/// so.
void _compare(Info info, Env env) {
  final m = installed(env).where((m) => m.id == info.id).firstOrNull;
  if (m == null || !info.installable) return;
  if (m.sha256 == info.sha256) {
    info.choices = [
      for (final c in info.choices) Choice(c.id, c.id == 'install' && info.format != Format.exe && info.format != Format.msi ? 'Install again' : c.label),
    ];
    return;
  }
  final date = m.installedAt.length >= 10 ? m.installedAt.substring(0, 10) : 'an unknown date';
  final from = m.origin.isEmpty ? 'an unknown place' : m.origin;
  info.replaces = 'This replaces "${m.name}" you installed on $date from ${clean(from, 300)}. '
      'It is a different file that uses the same name.';
  final windows = info.format == Format.exe || info.format == Format.msi;
  info.choices = [
    // A Windows program can live beside the other one.
    if (windows) ...info.choices.map((c) => Choice(c.id, '${c.label}, kept separate')),
    Choice('replace', 'Replace ${m.name}'),
  ];
}

Future<String?> installedVersion(Env env, String package) async {
  if (!pacmanName.hasMatch(package)) return null;
  final r = await env.run('/usr/bin/pacman', ['-Q', '--', package]);
  final parts = (r.stdout as String).trim().split(' ');
  return r.exitCode == 0 && parts.length == 2 ? clean(parts[1], 60) : null;
}

/// Flathub's list as Flatpak already keeps it here (nothing is fetched).
List<File> _appstreams(Env env) => [
      for (final base in ['${env.dataHome}/flatpak', env.system('/var/lib/flatpak')])
        // Flatpak often keeps it unpacked too, which is quicker to read.
        ['$base/appstream/flathub/x86_64/active/appstream.xml', '$base/appstream/flathub/x86_64/active/appstream.xml.gz']
            .map(File.new)
            .where((f) => f.existsSync())
            .firstOrNull,
    ].nonNulls.toList();

final _idTag = RegExp(r'<id>([^<]+)</id>'), _nameTag = RegExp(r'<name>([^<]+)</name>');
final _desktopSuffix = RegExp(r'\.desktop$');

/// The first application on Flathub whose name or id ends as one of [wanted].
Future<Alternative?> flathub(Env env, Set<String> wanted) async {
  for (final file in _appstreams(env)) {
    var id = '', name = '', inside = false, read = 0;
    try {
      var bytes = file.openRead();
      if (file.path.endsWith('.gz')) bytes = bytes.transform(gzip.decoder);
      final lines = bytes.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());
      await for (final line in lines) {
        if ((read += line.length) > 256 << 20) break;
        if (line.contains('<component')) {
          (id, name, inside) = ('', '', true);
        } else if (!inside) {
          continue;
        }
        // Most lines are descriptions and releases: skip them cheaply.
        final isId = id.isEmpty && line.contains('<id>'), isName = name.isEmpty && line.contains('<name>');
        if (!isId && !isName) continue;
        if (isId) id = _idTag.firstMatch(line)?[1]?.replaceAll(_desktopSuffix, '') ?? '';
        if (isName) name = _nameTag.firstMatch(line)?[1] ?? '';
        if (name.isEmpty || !appIdPattern.hasMatch(id)) continue;
        // Only the same name: a near miss could be a different program.
        if (wanted.contains(name.toLowerCase()) || wanted.contains(id.split('.').last.toLowerCase())) {
          return Alternative('flatpak', id);
        }
        inside = false;
      }
    } on Exception {
      // A damaged cache: no suggestion from it.
    }
  }
  return null;
}

/// Where else the app can be had, from this computer's own package lists.
Future<List<Alternative>> alternatives(Env env, String package, String name) async {
  final names = <String>{
    package.toLowerCase(),
    package.toLowerCase().replaceAll(RegExp(r'-(stable|desktop|bin)$'), ''),
  }.where(pacmanName.hasMatch).toList();
  final out = <Alternative>[];
  for (final n in names) {
    final r = await env.run('/usr/bin/pacman', ['-Si', '--', n]);
    if (r.exitCode != 0) continue;
    final version = RegExp(r'^Version\s*:\s*(\S+)', multiLine: true).firstMatch(r.stdout as String);
    out.add(Alternative('repo', n, version: clean(version?[1], 40), installed: await installedVersion(env, n) != null));
    break;
  }
  if (env.which('flatpak') != null) {
    final found = await flathub(env, {...names, name.toLowerCase()});
    if (found != null) out.add(found);
  }
  return out;
}

/// Asks the AUR whether it has [package] (by exact name, or name-bin). Sends
/// only the name, and only when the user asks.
Future<List<Alternative>> askAur(String package, Future<String> Function(Uri) get) async {
  final n = package.toLowerCase();
  if (!pacmanName.hasMatch(n)) return [];
  final uri = Uri.https('aur.archlinux.org', '/rpc/v5/info', {'arg[]': [n, '$n-bin']});
  final data = jsonDecode(await get(uri));
  return [
    for (final r in (data is Map && data['results'] is List ? data['results'] as List : const []))
      if (r is Map && (r['Name'] == n || r['Name'] == '$n-bin'))
        Alternative('aur', r['Name'] as String, version: clean('${r['Version'] ?? ''}', 40)),
  ];
}

Future<String> httpGet(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final response = await (await client.getUrl(uri)).close().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw const HttpException('The AUR did not answer.');
    final out = BytesBuilder();
    await for (final d in response.timeout(const Duration(seconds: 15))) {
      out.add(d);
      if (out.length > 1 << 20) throw const HttpException('The answer was too large.');
    }
    return utf8.decode(out.takeBytes());
  } finally {
    client.close(force: true);
  }
}
