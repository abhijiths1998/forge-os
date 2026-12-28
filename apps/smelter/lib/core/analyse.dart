// Everything that reads a file's contents. It runs only in the box (box.dart),
// except under the fuzzer: it asks nothing of the system beyond the box's own
// tools, and installs nothing.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'archive.dart';
import 'base.dart';
import 'desktop.dart';
import 'info.dart';

Format detect(RandomAccessFile f, Limits limits) {
  final length = f.lengthSync();
  if (length < 8) return Format.unknown;
  final h = readAt(f, 0, min(length, 512));
  if (hasMagic(h, [0x7f, 0x45, 0x4c, 0x46])) {
    return hasMagic(h, [0x41, 0x49], 8) && h.length > 10 && (h[10] == 1 || h[10] == 2)
        ? Format.appimage
        : Format.unknown;
  }
  if (hasMagic(h, ascii.encode('!<arch>\ndebian-binary'))) return Format.deb;
  if (hasMagic(h, [0xed, 0xab, 0xee, 0xdb])) return Format.rpm;
  if (hasMagic(h, ascii.encode('flatpak\u0000')) || hasMagic(h, ascii.encode('xdg-app\u0000'))) {
    return Format.flatpak;
  }
  if (hasMagic(h, ascii.encode('xar!'))) return Format.macpkg;
  if (hasMagic(h, ascii.encode('MZ'))) return Format.exe;
  if (hasMagic(h, [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])) {
    return _isMsi(f, h) ? Format.msi : Format.unknown;
  }
  if (length > 512 && hasMagic(readAt(f, length - 512, 4), ascii.encode('koly'))) return Format.dmg;
  if (hasMagic(h, [0x50, 0x4b, 0x03, 0x04])) {
    final (entries, _) = readZip(f, limits);
    return entries.any((e) => e.name == 'AndroidManifest.xml') ? Format.apk : Format.unknown;
  }
  // Pacman packages are compressed tars that open with their metadata files;
  // [inspect] decompresses to find out.
  if (compressorOf(h) != null) return Format.arch;
  final text = utf8.decode(h, allowMalformed: true).replaceFirst('\ufeff', '').trimLeft();
  if (text.startsWith('[Flatpak Ref]')) return Format.flatpakref;
  return Format.unknown;
}

/// An OLE file is an installer when its root storage has the MSI class id.
bool _isMsi(RandomAccessFile f, Uint8List h) {
  try {
    if (h.length < 52) return false;
    final d = ByteData.sublistView(h);
    final sector = 1 << d.getUint16(30, Endian.little);
    if (sector != 512 && sector != 4096) return false;
    final root = readAt(f, (d.getUint32(48, Endian.little) + 1) * sector, 128);
    const clsid = [0x84, 0x10, 0x0c, 0, 0, 0, 0, 0, 0xc0, 0, 0, 0, 0, 0, 0, 0x46];
    return hasMagic(root, clsid, 80);
  } on Refused {
    return false;
  }
}

Future<String> sha256Of(Env env, String path) async {
  final r = await env.run('sha256sum', ['--', path], timeout: env.limits.time);
  final hex = (r.stdout as String).replaceFirst(r'\', '').split(' ').first;
  if (r.exitCode != 0 || hex.length != 64) throw Refused('The file could not be read.');
  return hex;
}

/// Reads the file at [path]; [base] is its name. A refusal it expects is put in
/// the answer; anything else it throws is a bug (the box reports it as damage).
Future<Info> analyse(String path, String base, Env env) async {
  final file = File(path);
  final length = file.lengthSync();
  var format = Format.unknown;
  var unreadable = '';
  final sha = await sha256Of(env, path);
  final f = file.openSync();
  try {
    format = detect(f, env.limits);
  } on Refused catch (e) {
    unreadable = e.reason;
  } finally {
    f.closeSync();
  }
  final info = Info(path, format, length)..sha256 = sha;
  info.name = clean(base.replaceAll(RegExp(r'\.(AppImage|flatpakref|flatpak|pkg\.tar\.\w+|deb|rpm|exe|msi|apk|dmg|pkg)$', caseSensitive: false), ''), 80);
  final stage = env.stage();
  try {
    if (unreadable.isNotEmpty) throw Refused(unreadable);
    switch (format) {
      case Format.appimage:
        await _appimage(info, env);
      case Format.flatpakref:
        _flatpakref(info);
      case Format.flatpak:
        _bundle(info);
      case Format.arch:
        await _arch(info, env, stage);
      case Format.deb:
        await _deb(info, env, stage);
      case Format.rpm:
        await _rpm(info, env, stage);
      case Format.exe || Format.msi:
        _windows(info);
      case Format.apk:
        _apk(info, env);
      case Format.dmg || Format.macpkg:
        info.refusal = 'This is for macOS. It cannot run on this computer, and there is no way to convert it. '
            'Look for a Linux version on the maker\'s site, in Bloomery or on Flathub.';
      case Format.unknown:
        info.refusal = 'Smelter does not recognise what is inside this file, whatever its name says. '
            'It opens AppImage, Flatpak, Arch, Debian, RPM, Windows and Android packages.';
    }
  } on Refused catch (e) {
    info.refusal = e.reason;
  } finally {
    removeTree(env, stage.path);
  }
  // The file must not have changed under the reader.
  if (await sha256Of(env, path) != sha) info.refusal = 'The file changed while it was being read.';
  return info;
}

// --- AppImage ----------------------------------------------------------------

/// unsquashfs killed (-9: its time limit, or the kernel short of memory) or
/// refused a thread or memory says nothing about the image.
void _checkStopped(ProcessResult r) {
  if (r.exitCode == -9 || r.exitCode == -15) throw Refused(stoppedEarly);
  if (r.exitCode != 0 &&
      RegExp(r'^FATAL ERROR: ?(?:Out of memory|Failed to create thread)', multiLine: true).hasMatch('${r.stderr}')) {
    throw Refused(shortOfResources);
  }
}

/// The squashfs inside an AppImage. The listing is only used to count and size
/// what is there (a file name with a newline can forge lines of it); names and
/// links are read from the real files after extracting them.
class SquashFs {
  SquashFs._(this.env, this.path, this.offset, this.work);
  final Env env;
  final String path;
  final int offset;
  final Directory work;
  var _round = 0;

  static final _line = RegExp(
      r'^([bcdlps-])\S{9}\s+\S+/\S+\s+(\d+|\d+,\s*\d+)\s+\d{4}-\d\d-\d\d\s+\d\d:\d\d\s+squashfs-root(/.*)?$');

  static Future<SquashFs> open(Env env, String path, int offset, int fileSize, Directory work) async {
    final r = await env.run('unsquashfs', ['-no-progress', '-offset', '$offset', '-lln', path],
        cap: 32 << 20, timeout: env.limits.time);
    _checkStopped(r);
    if (r.exitCode != 0) throw Refused('The AppImage is damaged: its file system cannot be read.');
    final seen = <String>{};
    var total = 0, started = false;
    Never forged() => throw Refused('The AppImage has file names made to mislead.');
    for (final line in const LineSplitter().convert(r.stdout as String)) {
      final m = _line.firstMatch(line);
      if (m == null) {
        // Anything unexplained after the first entry is part of a file name.
        if (started && line.isNotEmpty) forged();
        continue;
      }
      started = true;
      if (m[3] == null) continue;
      var name = m[3]!.substring(1);
      if (m[1] == 'l') {
        final arrow = name.indexOf(' -> ');
        if (arrow < 0) forged();
        checkLength(name.substring(arrow + 4));
        name = name.substring(0, arrow);
      }
      if (m[1] != 'd' && m[1] != '-' && m[1] != 'l') throw Refused('It contains a device file.');
      safePath(name);
      if (!seen.add(name)) forged();
      if (m[1] == '-') total += int.tryParse(m[2]!) ?? 0;
      if (seen.length > env.limits.maxFiles) throw Refused('It has too many files.');
    }
    env.limits.check(total, fileSize);
    return SquashFs._(env, path, offset, work);
  }

  /// Extracts [names] (or the top level) into a folder of its own.
  Future<String> _extract(List<String> names) async {
    final to = '${work.path}/x${_round++}';
    final r = await env.run('/usr/bin/prlimit', [
      '--fsize=${64 << 20}',
      '--',
      '/usr/bin/unsquashfs',
      '-no-progress',
      '-no-xattrs',
      '-no-wildcards',
      if (names.isEmpty) ...['-max-depth', '1'],
      '-offset', '$offset',
      '-dest', to,
      path,
      ...names,
    ], cap: 1 << 20);
    // Killed half way, what is there is not what is in the image.
    _checkStopped(r);
    // A large program at the top is cut off at the size limit; that is fine.
    if (r.exitCode != 0 && !Directory(to).existsSync()) {
      throw Refused('The AppImage is damaged: its file system cannot be read.');
    }
    return to;
  }

  /// The names at the top of the image.
  Future<List<String>> top() async {
    final dir = await _extract(const []);
    return [for (final e in Directory(dir).listSync(followLinks: false)) e.path.substring(dir.length + 1)]..sort();
  }

  /// The bytes of the file [name] leads to inside the image, or null.
  Future<Uint8List?> read(String name, int cap) async {
    var at = name;
    for (var hop = 0; hop < 8; hop++) {
      if (at.isEmpty || at.startsWith('-')) return null;
      final dir = await _extract([at]);
      final parts = at.split('/');
      var here = dir, followed = false;
      for (var i = 0; i < parts.length && !followed; i++) {
        here = '$here/${parts[i]}';
        final type = FileSystemEntity.typeSync(here, followLinks: false);
        if (type == FileSystemEntityType.link) {
          // Follow it within the image, never on this system.
          final target = Link(here).targetSync();
          if (target.startsWith('/')) return null;
          final out = parts.sublist(0, i);
          for (final p in [...target.split('/'), ...parts.sublist(i + 1)]) {
            if (p == '..') {
              if (out.isEmpty) return null;
              out.removeLast();
            } else if (p.isNotEmpty && p != '.') {
              out.add(p);
            }
          }
          if (out.length > maxDepth) return null;
          at = out.join('/');
          followed = true;
        } else if (type == FileSystemEntityType.notFound) {
          return null;
        }
      }
      if (followed) continue;
      final f = File(here);
      return f.statSync().type == FileSystemEntityType.file && f.lengthSync() <= cap ? f.readAsBytesSync() : null;
    }
    return null;
  }
}

bool isPng(List<int> b) => hasMagic(b, [0x89, 0x50, 0x4e, 0x47]);
bool isSvg(List<int> b) =>
    utf8.decode(b.sublist(0, min(b.length, 2000)), allowMalformed: true).contains('<svg');

/// The appimage's desktop entry and icon (bytes, extension).
Future<(Map<String, String>, Uint8List?, String)> appImageMeta(SquashFs fs) async {
  var desktop = <String, String>{};
  for (final n in await fs.top()) {
    if (!n.endsWith('.desktop')) continue;
    final b = await fs.read(n, 64 << 10);
    if (b != null) desktop = parseDesktop(utf8.decode(b, allowMalformed: true));
    break;
  }
  final icon = desktop['Icon'] ?? '';
  final candidates = [
    if (icon.isNotEmpty && !icon.contains('/') && icon.length < 200) ...[
      for (final s in ['256x256', '512x512', '128x128']) 'usr/share/icons/hicolor/$s/apps/$icon.png',
      '$icon.png',
      '$icon.svg',
      'usr/share/icons/hicolor/scalable/apps/$icon.svg',
    ],
    '.DirIcon',
  ];
  for (final c in candidates) {
    final b = await fs.read(c, 2 << 20);
    if (b != null && smallPng(b)) return (desktop, b, 'png');
    if (b != null && !isPng(b) && b.length < 512 << 10 && isSvg(b)) return (desktop, b, 'svg');
  }
  return (desktop, null, '');
}

Future<void> _appimage(Info info, Env env) async {
  final f = File(info.path).openSync();
  late final Elf elf;
  late final bool type2;
  try {
    type2 = readAt(f, 10, 1)[0] == 2;
    elf = Elf.read(f, 0, info.fileSize) ?? (throw Refused('The program header is damaged.'));
    if (type2 && !hasMagic(readAt(f, elf.sectionEnd, 4), ascii.encode('hsqs'))) {
      throw Refused('The AppImage is damaged: no file system where one should be.');
    }
    info.signature = _appImageSigned(f, elf)
        ? 'Carries a signature. Smelter does not check it.'
        : 'Not signed.';
  } finally {
    f.closeSync();
  }
  if (!type2) {
    throw Refused('This is an old type 1 AppImage, which Smelter does not read. Ask the maker for a current one.');
  }
  info.installedSize = info.fileSize;
  if (env.which('unsquashfs') == null) {
    info.warnings.add('squashfs-tools is not installed, so its name and icon cannot be read.');
  } else {
    final work = env.stage();
    try {
      final fs = await SquashFs.open(env, info.path, elf.sectionEnd, info.fileSize, work);
      final (desktop, icon, ext) = await appImageMeta(fs);
      if (desktop['Name'] != null) info.name = clean(desktop['Name'], 80);
      info.package = clean(desktop['Name'], 80);
      info.version = clean(desktop['X-AppImage-Version'], 40);
      info.description = clean(desktop['Comment'], 300);
      if (ext == 'png') info.icon = icon;
      if (ext == 'svg') info.extra['svg'] = utf8.decode(icon!, allowMalformed: true);
      final words = splitExec(desktop['Exec'] ?? '');
      info.extra['fieldCode'] = words.where(fieldCodes.contains).firstOrNull ?? '';
      info.extra['categories'] = clean(desktop['Categories'], 500);
    } finally {
      removeTree(env, work.path);
    }
  }
}

bool _appImageSigned(RandomAccessFile f, Elf elf) {
  // The signature lives in a .sha256_sig section, empty (zeros) when unsigned.
  final h = readAt(f, 0, 64), d = ByteData.sublistView(h);
  if (!elf.is64) return false;
  final shoff = d.getUint64(40, Endian.little);
  final size = d.getUint16(58, Endian.little), count = d.getUint16(60, Endian.little), names = d.getUint16(62, Endian.little);
  if (size < 64 || count > 200 || names >= count || shoff + size * count > f.lengthSync()) return false;
  ByteData section(int i) => ByteData.sublistView(readAt(f, shoff + i * size, 64));
  final table = section(names).getUint64(24, Endian.little);
  for (var i = 0; i < count; i++) {
    final s = section(i);
    final at = table + s.getUint32(0, Endian.little);
    if (at + 12 > f.lengthSync() || ascii.decode(readAt(f, at, 12), allowInvalid: true) != '.sha256_sig\u0000') continue;
    final offset = s.getUint64(24, Endian.little), length = min(s.getUint64(32, Endian.little), 4096);
    return offset + length <= f.lengthSync() && readAt(f, offset, length).any((b) => b != 0);
  }
  return false;
}

// --- Flatpak -----------------------------------------------------------------

/// The keys of the [Flatpak Ref] group. A repeated group or key is refused:
/// Smelter and Flatpak might each read a different one.
Map<String, String> parseFlatpakref(String text) {
  final keys = <String, String>{};
  final groups = <String>{};
  var inside = false;
  for (var line in const LineSplitter().convert(text.replaceFirst('\ufeff', ''))) {
    line = line.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[')) {
      if (!line.endsWith(']') || !groups.add(line)) throw Refused('The reference file repeats or breaks a section.');
      inside = line == '[Flatpak Ref]';
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) throw Refused('The reference file is damaged.');
    if (!inside) continue;
    final key = line.substring(0, eq).trim(), value = line.substring(eq + 1).trim();
    if (keys.containsKey(key)) throw Refused('The reference file gives ${clean(key, 40)} twice.');
    if (value.length > 16 << 10 || value.contains(RegExp(r'[\p{Cc}\p{Cf}]', unicode: true))) {
      throw Refused('The reference file has hidden characters.');
    }
    keys[key] = value;
  }
  return keys;
}

bool secureUrl(String s) => RegExp(r'^https://[A-Za-z0-9.-]+(:\d+)?(/[A-Za-z0-9._~%/?=&+-]*)?$').hasMatch(s);

void _flatpakref(Info info) {
  if (info.fileSize > 256 << 10) throw Refused('It is far too large for a Flatpak reference.');
  final keys = parseFlatpakref(utf8.decode(File(info.path).readAsBytesSync(), allowMalformed: true));
  final app = keys['Name'] ?? '', url = keys['Url'] ?? '', runtime = keys['RuntimeRepo'] ?? '';
  final branch = keys['Branch'] ?? 'master', gpg = keys['GPGKey'] ?? '';
  if (!appIdPattern.hasMatch(app)) throw Refused('It does not name a valid application.');
  if (!secureUrl(url)) throw Refused('Its repository address is not a secure (https) one.');
  if (runtime.isNotEmpty && !secureUrl(runtime)) throw Refused('Its runtime repository is not a secure (https) one.');
  if (!RegExp(r'^[A-Za-z0-9._-]{1,100}$').hasMatch(branch)) throw Refused('Its branch is not a valid one.');
  if (!RegExp(r'^[A-Za-z0-9+/=]*$').hasMatch(gpg)) throw Refused('Its signing key is damaged.');
  if ((keys['IsRuntime'] ?? 'false') != 'false') throw Refused('It installs a runtime, not an application.');
  info.package = app;
  info.name = clean(keys['Title'], 80).isEmpty ? app : clean(keys['Title'], 80);
  info.version = branch;
  info.description = clean(keys['Comment'] ?? keys['Description'], 300);
  info.extra.addAll({'url': url, 'branch': branch, 'gpgKey': gpg, 'runtimeRepo': runtime, 'title': info.name});
  info.signature = gpg.isNotEmpty
      ? 'The repository signs its packages; Flatpak checks them.'
      : 'The repository gives no signing key.';
}

void _bundle(Info info) {
  final f = File(info.path).openSync();
  late final Map<String, String> found;
  try {
    found = bundleStrings(f, const {'ref', 'origin', 'runtime-repo'});
  } finally {
    f.closeSync();
  }
  final ref = found['ref'] ?? (throw Refused('The bundle is damaged.'));
  // Installing it adds these as software sources.
  for (final (key, extra) in [('origin', 'url'), ('runtime-repo', 'runtimeRepo')]) {
    final url = found[key] ?? '';
    if (url.isEmpty) continue;
    if (!secureUrl(url)) throw Refused('It would add a software source whose address is not a secure (https) one.');
    info.extra[extra] = url;
  }
  final m = RegExp(r'^app/([^/]+)/[a-z0-9_]+/([A-Za-z0-9._-]+)$').firstMatch(ref);
  if (m == null || !appIdPattern.hasMatch(m[1]!)) throw Refused('The bundle does not hold an application.');
  info.package = m[1]!;
  info.name = m[1]!;
  info.version = clean(m[2], 40);
  info.signature = 'Single-file bundles are usually unsigned; Smelter does not check.';
}

// --- Arch --------------------------------------------------------------------

String _shape(Entry e) => '${safePath(e.path)}\u0000${e.kind.name}\u0000${e.size}\u0000${e.mode}\u0000${e.link}';

/// The package read twice: by Smelter's reader, and by libarchive (which
/// pacman uses). Any difference at all, and it is refused.
Future<(File, List<Entry>)> archView(Env env, File plain, Directory stage) async {
  final mine = readTar(plain, env.limits);
  final head = plain.openSync();
  final first = head.lengthSync() == 0 ? 0 : head.readByteSync();
  head.closeSync();
  // libarchive guesses formats: never hand it something that could pass for
  // an mtree listing.
  if (mine.isEmpty || first == 0x23) throw Refused('This is a compressed archive, not a package Smelter knows.');
  final again = File('${stage.path}/libarchive.tar');
  await pipeCapped(env, 'bsdtar', ['-c', '-f', '-', '--format=pax', '@${plain.path}'], again, packed: plain.lengthSync());
  final theirs = readTar(again, env.limits);
  var same = mine.length == theirs.length;
  for (var i = 0; same && i < mine.length; i++) {
    same = _shape(mine[i]) == _shape(theirs[i]);
  }
  if (!same) throw Refused('Two readers see different things in this package, so it is not to be trusted.');
  // Whichever reader saw an owner or a capability, it counts.
  for (var i = 0; i < mine.length; i++) {
    theirs[i].owned |= mine[i].owned;
    theirs[i].caps |= mine[i].caps;
  }
  return (again, theirs);
}

Future<void> _arch(Info info, Env env, Directory stage) async {
  final input = File(info.path);
  final f = input.openSync();
  final head = readAt(f, 0, 8);
  f.closeSync();
  final plain = File('${stage.path}/pkg.tar');
  await pipeCapped(env, compressorOf(head)!, ['-dc'], plain, input: input, packed: info.fileSize);
  final (tar, entries) = await archView(env, plain, stage);
  final paths = <String>{};
  for (final e in entries) {
    final p = safePath(e.path);
    if (p.isEmpty) continue;
    if (!paths.add(p)) throw Refused('It lists ${clean(p, 80)} twice.');
    if (e.kind == Kind.device) throw Refused('It contains a device file.');
    if (p.startsWith('.') || e.kind == Kind.dir) continue;
    info.fileCount++;
    if (info.files.length < 5000) info.files.add('/${clean(p, 299)}');
  }
  Entry? dot(String name) => entries.where((e) => safePath(e.path) == name).firstOrNull;
  final meta = dot('.PKGINFO');
  if (meta == null) throw Refused('This is a compressed archive, not a package Smelter knows.');
  if (meta.kind != Kind.file) throw Refused('The package description is not a file.');
  // Read as libalpm reads it: at the first "=", spaces or none.
  final keys = <String, List<String>>{};
  for (final line in utf8.decode(readEntry(tar, meta), allowMalformed: true).split('\n')) {
    final eq = line.indexOf('=');
    if (eq > 0 && !line.startsWith('#')) {
      keys.putIfAbsent(line.substring(0, eq).trim(), () => []).add(line.substring(eq + 1).trim());
    }
  }
  for (final k in ['pkgname', 'pkgver']) {
    if (keys[k]?.length != 1) throw Refused('The package does not say one $k.');
  }
  final name = keys['pkgname']!.single;
  if (!pacmanName.hasMatch(name)) throw Refused('The package name is not a valid one.');
  info.name = info.package = name;
  info.version = clean(keys['pkgver']!.single, 60);
  info.description = clean(keys['pkgdesc']?.first, 300);
  info.installedSize = int.tryParse(keys['size']?.first ?? '') ?? 0;
  for (final (key, extra) in const [('replaces', 'replaces'), ('conflict', 'conflicts'), ('provides', 'provides')]) {
    final names = [for (final v in keys[key] ?? const <String>[]) v.split(RegExp('[<>=]')).first.trim()]
      ..removeWhere((n) => n.isEmpty);
    if (names.any((n) => !RegExp(r'^[A-Za-z0-9@_+][A-Za-z0-9@._+:-]*$').hasMatch(n))) {
      throw Refused('It gives something that is not a package name under $key.');
    }
    final all = names.toSet().join(' ');
    if (all.length > 8000) throw Refused('Its list of $key is too long to show.');
    if (all.isNotEmpty) info.extra[extra] = all;
  }
  info.powers = powersOf(entries);
  final script = dot('.INSTALL');
  if (script != null) {
    if (script.kind != Kind.file) throw Refused('The install script is not a plain file.');
    // It is shown whole, or the package is not installed.
    Never tooBig() => throw Refused('Its install script is too big to show, so Smelter will not run it.');
    if (script.size > 64 << 10) tooBig();
    final text = visible(utf8.decode(readEntry(tar, script, 64 << 10), allowMalformed: true));
    if (text.length > 128 << 10) tooBig();
    info.script = text;
    info.extra['scripts'] = 'yes';
    info.warnings.add('It has an install script that will run as the administrator. Read it below.');
  }
  if (env.has('/usr/bin/pacman')) {
    final db = env.stage();
    try {
      Directory('${db.path}/local').createSync();
      final r = await env.run('/usr/bin/pacman',
          ['--config', '/dev/null', '--dbpath', db.path, '--logfile', '/dev/null', '-Qip', '--', info.path]);
      String? field(String key) =>
          RegExp('^$key\\s*: (.*)\$', multiLine: true).firstMatch(r.stdout as String)?[1]?.trim();
      if (r.exitCode != 0 || field('Name') != name || field('Version') != keys['pkgver']!.single) {
        throw Refused('pacman reads this package differently (or not at all), so it is not to be trusted.');
      }
    } finally {
      removeTree(env, db.path);
    }
  }
}

/// Places where a file does something to the whole computer, worst first.
const _places = [
  (r'^(usr/share/libalpm|etc/pacman\.d)/(hooks|scripts)/', 'Runs a script every time packages change'),
  (r'^etc/pacman(\.conf$|\.d/)', 'Changes where this computer gets its packages'),
  (r'^(etc|usr/lib)/sudoers(\.d)?(/|$)', 'Changes who may act as administrator (sudo)'),
  (r'^(etc|usr/share|usr/local/share)/polkit-1/rules\.d/', 'Changes what may be done without asking for a password'),
  (r'^(etc|usr/share|usr/local/share)/polkit-1/', 'Adds actions that can ask for administrator rights'),
  (r'^etc/(passwd|shadow|group|gshadow|subuid|subgid|login\.defs|shells)(-|$)', 'Changes the user accounts of this computer'),
  (r'^(etc|usr/lib)/ssh/|^(root|home)/|^etc/skel/\.ssh/', 'Changes remote login (SSH) or files in a home folder'),
  (r'^(etc|usr/lib)/(NetworkManager|networkd-dispatcher)/|^etc/(hosts|resolv\.conf|nsswitch\.conf|nftables|iptables|ufw|firewalld|ca-certificates|ssl)|^usr/share/ca-certificates/', 'Changes how this computer uses the network or whom it trusts'),
  (r'^(boot|efi)/|^etc/(default/grub|grub\.d|fstab|crypttab)', 'Changes what starts when the computer is turned on'),
  (r'^etc/ld\.so\.(preload|conf)', 'Changes which libraries every program loads'),
  (r'^(etc/pam\.d|etc/security|usr/lib/security)(/|$)', 'Changes how logging in works'),
  (r'^(etc|run|usr/lib|usr/local/lib)/systemd/(system|user)-preset/', 'Changes which services start by themselves'),
  (r'^(etc|run|usr/lib|usr/local/lib)/systemd/(system|user)/', 'Adds or changes services that run in the background'),
  (r'^(etc|run|usr/lib|usr/local/lib)/systemd/', 'Changes how the system starts, sleeps or runs'),
  (r'^(etc|usr/share|usr/local/share)/dbus-1/(system-services|system\.d)/', 'Adds a service that runs as the administrator when asked'),
  (r'^(etc|run|usr/lib)/udev/', 'Runs rules whenever hardware is plugged in'),
  (r'^(etc/profile|etc/profile\.d/|etc/bash\.|etc/zsh|etc/fish/|usr/share/fish/vendor_conf\.d/|etc/skel/|etc/environment|(etc|usr/lib)/environment\.d/|etc/X11/(xinit|Xsession))',
      'Runs or changes things every time someone logs in or opens a shell'),
  (r'^(etc/xdg|usr/share/gnome)/autostart/|^etc/skel/\.config/autostart/', 'Starts a program every time someone logs in'),
  (r'^(etc/cron|var/spool/cron)', 'Runs on a schedule'),
  (r'^(etc|run|usr/lib)/(tmpfiles\.d)/', 'Creates or changes system files at every start'),
  (r'^(etc|run|usr/lib)/sysusers\.d/', 'Creates users or groups'),
  (r'^(etc|run|usr/lib)/(modules-load\.d|modprobe\.d)/|^usr/lib/(modules|dkms)/|^usr/src/', 'Loads or changes kernel modules'),
  (r'^(etc|usr/lib)/(initcpio|kernel|binfmt\.d|sysctl\.d)(/|\.|$)', 'Changes kernel settings or what runs while the computer starts'),
];

/// What the package can do beyond adding a program, from every entry in it:
/// one plain sentence each, with an example.
List<String> powersOf(List<Entry> entries) {
  final found = <String, (String, int)>{};
  void note(String sentence, String path) {
    final old = found[sentence];
    found[sentence] = (old?.$1 ?? path, (old?.$2 ?? 0) + 1);
  }

  final places = [for (final (pattern, sentence) in _places) (RegExp(pattern), sentence)];
  for (final e in entries) {
    final path = safePath(e.path);
    if (path.isEmpty || path.startsWith('.')) continue;
    // The merged /usr: these are one folder under several names.
    final at = path
        .replaceFirst(RegExp(r'^(usr/)?(lib|lib32|lib64)/'), 'usr/lib/')
        .replaceFirst(RegExp(r'^(usr/sbin|sbin|bin)/'), 'usr/bin/')
        .replaceFirst(RegExp(r'^var/run/'), 'run/');
    if (e.kind != Kind.dir) {
      for (final (pattern, sentence) in places) {
        if (pattern.hasMatch(at)) {
          note(sentence, path);
          break;
        }
      }
    }
    if (e.setuid) note('Has a program that runs with the rights of its owner, such as the administrator (setuid/setgid)', path);
    if (e.caps) note('Gives a program special system powers (file capabilities)', path);
    if (e.owned) note('Gives files to a user other than the administrator', path);
    if (e.kind != Kind.symlink && e.mode & 2 != 0 && !(e.kind == Kind.dir && e.mode & 0x200 != 0)) {
      note('Leaves files or folders anyone can change', path);
    }
  }
  const attributes = ['Has a program that', 'Gives a program', 'Gives files', 'Leaves files'];
  final order = [for (final (_, s) in places.map((p) => (p.$1, p.$2))) s];
  int rank(String s) {
    final a = attributes.indexWhere(s.startsWith);
    // Rights and owners come right after the hooks and sudo.
    return a >= 0 ? 6 + a : order.indexOf(s) * 10;
  }

  return [
    for (final s in found.keys.toList()..sort((a, b) => rank(a).compareTo(rank(b))))
      '$s: /${clean(found[s]!.$1, 200)}${found[s]!.$2 > 1 ? ' (and ${found[s]!.$2 - 1} more)' : ''}',
  ];
}

/// Folders that mean a package needs to be part of the system.
const _system = {
  'etc/systemd': 'system services',
  'lib/systemd': 'system services',
  'usr/lib/systemd': 'system services',
  'etc/init.d': 'system services',
  'usr/share/dbus-1/system-services': 'a system service',
  'usr/share/dbus-1/system.d': 'a system service',
  'etc/dbus-1': 'a system service',
  'usr/share/polkit-1': 'administrator permissions',
  'etc/polkit-1': 'administrator permissions',
  'lib/modules': 'kernel modules',
  'usr/lib/modules': 'kernel modules',
  'usr/src': 'kernel modules',
  'usr/lib/dkms': 'kernel modules',
  'lib/udev': 'hardware rules',
  'usr/lib/udev': 'hardware rules',
  'etc/udev': 'hardware rules',
  'usr/lib/python3/dist-packages': 'Debian\'s system Python',
  'usr/lib/python3/site-packages': 'the system Python',
};

/// What a contained install of a foreign package would consist of.
class Unpack {
  Unpack(this.tree);
  final Map<String, Entry> tree;

  /// The program inside, and its arguments.
  String exec = '';
  List<String> args = [];
  String? fieldCode, icon, comment, categories, name;

  /// Which of /etc and /var it has files for, which are not written.
  List<String> left = [];

  /// What gets written: only usr/ and opt/.
  Iterable<Entry> get wanted => tree.values.where((e) => e.path.startsWith('usr/') || e.path.startsWith('opt/'));
}

/// Decides whether the files in [tar] can run from a folder in your home, and
/// how. Throws [Refused] with the reason when they can't.
Unpack planUnpack(Env env, File tar, List<Entry> entries, String package, {List<String>? notes}) {
  for (final e in entries) {
    if (e.setuid) throw Refused('It needs a program with administrator rights (setuid): ${clean(e.path, 80)}.');
  }
  final dropped = <String>[];
  final tree = checkTree(entries, dropped: dropped);
  if (dropped.isNotEmpty) notes?.add('${dropped.length} links into the rest of the system will be left out.');
  for (final e in tree.values) {
    for (final s in _system.entries) {
      if (e.path.startsWith('${s.key}/') && e.kind != Kind.dir) {
        throw Refused('It needs ${s.value} (/${clean(e.path, 100)}), which a contained install cannot give.');
      }
    }
  }
  final plan = Unpack(tree);

  // Libraries: brought along, or the system's.
  final brought = {for (final e in tree.values) if (e.kind != Kind.dir) e.path.split('/').last};
  final missing = <String>{};
  final f = tar.openSync();
  try {
    for (final e in plan.wanted) {
      if (e.kind != Kind.file || e.size < 64 || !(e.mode & 0x49 != 0 || e.path.contains('.so'))) continue;
      final elf = Elf.read(f, e.offset, e.size);
      if (elf == null) continue;
      for (final lib in elf.needed) {
        final dirs = elf.is64 ? env.libDirs : [...env.libDirs, '/usr/lib32'];
        if (!brought.contains(lib) && !dirs.any((d) => File('$d/$lib').existsSync())) missing.add(clean(lib, 60));
      }
    }
  } finally {
    f.closeSync();
  }
  if (missing.isNotEmpty) {
    throw Refused('It needs libraries this system does not have: ${(missing.toList()..sort()).take(8).join(', ')}.');
  }

  /// A path or command from the package's launcher, as a file in the package.
  String? inside(String command) {
    for (final c in command.startsWith('/') ? [command.substring(1)] : ['usr/bin/$command', 'usr/games/$command']) {
      final real = resolve(tree, c);
      if (real != null && tree[real]?.kind == Kind.file && (real.startsWith('usr/') || real.startsWith('opt/'))) {
        return real;
      }
    }
    return null;
  }

  final desktops = tree.values
      .where((e) => e.kind == Kind.file && e.path.startsWith('usr/share/applications/') && e.path.endsWith('.desktop'))
      .toList();
  var keys = <String, String>{};
  for (final d in desktops) {
    final k = parseDesktop(utf8.decode(readEntry(tar, d, 64 << 10), allowMalformed: true));
    if (k['NoDisplay'] == 'true' || (k['Exec'] ?? '').isEmpty) continue;
    keys = k;
    break;
  }
  final words = splitExec(keys['Exec'] ?? '');
  var program = words.isEmpty ? null : inside(words.first);
  if (words.isNotEmpty && program == null) {
    throw Refused('Its launcher starts "${clean(words.first, 80)}", which the package does not contain.');
  }
  if (program == null) {
    final bins = tree.values.where((e) => e.path.startsWith('usr/bin/') && e.kind != Kind.dir).toList();
    if (bins.length == 1) program = inside(bins.first.path.substring('usr/bin/'.length));
    if (program == null) {
      final own = inside(package);
      program = own;
    }
  }
  if (program == null) throw Refused('Smelter cannot tell which program in it to start.');

  // A launch script with the system paths written into it would not find them.
  final e = tree[program]!;
  final start = readEntry(tar, Entry(e.path, e.kind, size: min(e.size, 64 << 10), offset: e.offset));
  if (hasMagic(start, [0x23, 0x21])) {
    final script = utf8.decode(start, allowMalformed: true);
    if (RegExp('/opt/|/usr/(share|lib)/${RegExp.escape(package)}').hasMatch(script)) {
      throw Refused('Its start script expects to be installed system-wide.');
    }
    final interpreter = script.split('\n').first.substring(2).trim().split(' ').first;
    if (interpreter.startsWith('/') && !File(interpreter).existsSync()) {
      throw Refused('It needs ${clean(interpreter, 60)}, which this system does not have.');
    }
  }
  plan.left = [
    for (final top in ['etc', 'var'])
      if (tree.values.any((e) => e.kind != Kind.dir && e.path.startsWith('$top/'))) top,
  ];
  plan.exec = program;
  plan.args = words.skip(1).where((w) => !w.startsWith('%')).toList();
  plan.fieldCode = words.where(fieldCodes.contains).firstOrNull;
  plan.name = keys['Name'];
  plan.comment = keys['Comment'];
  plan.categories = keys['Categories'];

  final icon = keys['Icon'] ?? '';
  if (icon.isNotEmpty) {
    final candidates = [
      if (icon.startsWith('/')) icon.substring(1),
      for (final s in ['256x256', '512x512', '128x128', '64x64', '48x48'])
        'usr/share/icons/hicolor/$s/apps/$icon.png',
      'usr/share/icons/hicolor/scalable/apps/$icon.svg',
      'usr/share/pixmaps/$icon.png',
      'usr/share/pixmaps/$icon.svg',
    ];
    for (final c in candidates) {
      final real = resolve(tree, c);
      if (real != null && tree[real]?.kind == Kind.file && RegExp(r'\.(png|svg)$').hasMatch(real)) {
        plan.icon = real;
        break;
      }
    }
  }
  return plan;
}

/// The files of a deb or rpm, decompressed into [stage], and their list.
Future<(File, List<Entry>)> payload(Format format, File file, Env env, Directory stage) async {
  final out = File('${stage.path}/data');
  if (format == Format.rpm) {
    final (start, size) = _rpmPayload(file);
    final f = file.openSync();
    final head = readAt(f, start, min(size, 8));
    f.closeSync();
    final tool = compressorOf(head);
    await pipeCapped(env, tool ?? 'cat', tool == null ? [] : ['-dc'], out,
        input: file, start: start, packed: size);
    return (out, readCpio(out, env.limits));
  }
  await _debMember(env, file, 'data.tar', out);
  return (out, readTar(out, env.limits));
}

Future<void> _debMember(Env env, File deb, String prefix, File out) async {
  final f = deb.openSync();
  late final (int, int) at;
  late final Uint8List head;
  try {
    final members = readAr(f);
    final name = members.keys.where((k) => k.startsWith(prefix)).firstOrNull;
    if (name == null) throw Refused('The package is missing $prefix.');
    at = members[name]!;
    head = readAt(f, at.$1, min(at.$2, 8));
  } finally {
    f.closeSync();
  }
  final tool = compressorOf(head);
  await pipeCapped(env, tool ?? 'cat', tool == null ? [] : ['-dc'], out,
      input: deb, start: at.$1, end: at.$1 + at.$2, packed: at.$2);
}

Future<void> _foreign(Info info, Env env, Directory stage) async {
  final (tar, entries) = await payload(info.format, File(info.path), env, stage);
  info.installedSize = entries.fold(0, (a, e) => a + e.size);
  final notes = <String>[];
  final plan = planUnpack(env, tar, entries, info.package, notes: notes);
  final files = plan.wanted.where((e) => e.kind != Kind.dir);
  info.fileCount = files.length;
  info.files = [for (final e in files.take(5000)) '/${clean(e.path, 299)}'];
  if (plan.name != null) info.name = clean(plan.name, 80);
  if (plan.icon != null && plan.icon!.endsWith('.png')) {
    final bytes = readEntry(tar, plan.tree[plan.icon]!, 2 << 20);
    if (smallPng(bytes)) info.icon = bytes;
  }
  info.warnings.addAll(notes);
}

Future<void> _deb(Info info, Env env, Directory stage) async {
  final control = File('${stage.path}/control.tar');
  await _debMember(env, File(info.path), 'control.tar', control);
  final entries = readTar(control, env.limits);
  Entry? member(String n) => entries.where((e) => e.path == n || e.path == './$n').firstOrNull;
  final meta = member('control') ?? (throw Refused('The package has no description of itself.'));
  final keys = <String, String>{};
  for (final line in utf8.decode(readEntry(control, meta), allowMalformed: true).split('\n')) {
    final c = line.indexOf(':');
    if (c > 0 && !line.startsWith(' ')) keys.putIfAbsent(line.substring(0, c), () => line.substring(c + 1).trim());
  }
  final package = keys['Package'] ?? '';
  if (!RegExp(r'^[a-z0-9][a-z0-9+.-]+$').hasMatch(package)) throw Refused('The package name is not a valid one.');
  info.name = info.package = package;
  info.version = clean(keys['Version'], 60);
  info.description = clean(keys['Description'], 300);
  final f = File(info.path).openSync();
  try {
    info.signature = readAr(f).keys.any((k) => k.startsWith('_gpg'))
        ? 'Carries a signature. Smelter cannot check it.'
        : 'Not signed.';
  } finally {
    f.closeSync();
  }
  final scripts = [for (final n in ['preinst', 'postinst', 'prerm', 'postrm']) if (member(n) != null) n];
  if (scripts.isNotEmpty) info.warnings.add('It has setup scripts (${scripts.join(', ')}), which Smelter never runs.');
  if (scripts.isNotEmpty) info.extra['scripts'] = 'yes';
  await _foreign(info, env, stage);
}

const _rpmTags = {1000, 1001, 1002, 1004, 1023, 1024, 1025, 1026, 1030};
const _rpmSignatureTags = {267, 268, 1002, 1005};

(Map<int, Object>, Map<int, Object>, int) _rpmHeaders(RandomAccessFile f) {
  final (sig, end) = readRpmHeader(f, 96, _rpmSignatureTags);
  final (main, start) = readRpmHeader(f, end + (8 - end % 8) % 8, {..._rpmTags, 267, 268});
  return (sig, main, start);
}

(int, int) _rpmPayload(File file) {
  final f = file.openSync();
  try {
    final (_, _, start) = _rpmHeaders(f);
    final size = f.lengthSync() - start;
    if (size <= 0) throw Refused('The package has no contents.');
    return (start, size);
  } finally {
    f.closeSync();
  }
}

Future<void> _rpm(Info info, Env env, Directory stage) async {
  final f = File(info.path).openSync();
  late final Map<int, Object> sig, h;
  try {
    (sig, h, _) = _rpmHeaders(f);
  } finally {
    f.closeSync();
  }
  String text(int tag) {
    final v = h[tag];
    return v is String ? v : (v is List<String> && v.isNotEmpty ? v.first : '');
  }

  final package = text(1000);
  if (!validPackage(Format.rpm, package)) throw Refused('The package name is not a valid one.');
  info.name = info.package = package;
  info.version = clean('${text(1001)}-${text(1002)}', 60);
  info.description = clean(text(1004), 300);
  info.signature = [267, 268, 1002, 1005].any(sig.containsKey) || [267, 268].any(h.containsKey)
      ? 'Signed. Smelter cannot check it without the maker\'s key.'
      : 'Not signed.';
  final modes = h[1030];
  if (modes is List<int> && modes.any((m) => m & 0xf000 == 0x8000 && m & 0xc00 != 0)) {
    throw Refused('It needs programs with administrator rights (setuid).');
  }
  if ([1023, 1024, 1025, 1026].any(h.containsKey)) {
    info.extra['scripts'] = 'yes';
    info.warnings.add('It has setup scripts, which Smelter never runs.');
  }
  await _foreign(info, env, stage);
}

// --- Windows -----------------------------------------------------------------

void _windows(Info info) {
  final f = File(info.path).openSync();
  try {
    if (info.format == Format.exe) {
      final d = ByteData.sublistView(readAt(f, 0, 64));
      final pe = d.getUint32(60, Endian.little);
      if (!hasMagic(readAt(f, pe, 4), [0x50, 0x45, 0, 0])) throw Refused('This Windows program is damaged.');
      final coff = ByteData.sublistView(readAt(f, pe + 4, 20));
      final sections = coff.getUint16(2, Endian.little), optional = coff.getUint16(16, Endian.little);
      final opt = ByteData.sublistView(readAt(f, pe + 24, optional));
      final plus = optional > 2 && opt.getUint16(0, Endian.little) == 0x20b;
      final certificate = (plus ? 112 : 96) + 4 * 8;
      info.signature = certificate + 8 <= optional && opt.getUint32(certificate + 4, Endian.little) > 0
          ? 'Has a Windows (Authenticode) signature. Smelter does not check it.'
          : 'Not signed.';
      for (var i = 0; i < min(sections, 96); i++) {
        final s = readAt(f, pe + 24 + optional + i * 40, 40);
        if (!hasMagic(s, ascii.encode('.rsrc'))) continue;
        final v = ByteData.sublistView(s);
        final offset = v.getUint32(20, Endian.little);
        final size = min(v.getUint32(16, Endian.little), 8 << 20);
        if (offset + size > info.fileSize) break;
        final r = readAt(f, offset, size);
        final product = _versionString(r, 'ProductName');
        if (product.isNotEmpty) info.name = product;
        info.version = _versionString(r, 'ProductVersion');
        info.description = _versionString(r, 'FileDescription');
      }
    } else {
      info.signature = 'Smelter does not check installer signatures.';
    }
  } finally {
    f.closeSync();
  }
  info.package = info.name;
}

/// A value from a version resource: the key, padding, then UTF-16 text.
String _versionString(Uint8List b, String key) {
  final want = [for (final c in key.codeUnits) ...[c, 0], 0, 0];
  for (var i = 0; i + want.length < b.length; i += 2) {
    if (b[i] != want[0] || !hasMagic(b, want, i)) continue;
    var at = i + want.length;
    while (at + 1 < b.length && b[at] == 0 && b[at + 1] == 0) {
      at += 2;
    }
    final out = <int>[];
    while (at + 1 < b.length && out.length < 120 && (b[at] | b[at + 1]) != 0) {
      out.add(b[at] | b[at + 1] << 8);
      at += 2;
    }
    return clean(String.fromCharCodes(out), 80);
  }
  return '';
}

// --- Android -----------------------------------------------------------------

void _apk(Info info, Env env) {
  final f = File(info.path).openSync();
  try {
    final (entries, directory) = readZip(f, env.limits);
    final manifest = readAndroidManifest(readZipEntry(f, entries.firstWhere((e) => e.name == 'AndroidManifest.xml')));
    final package = manifest['package'] ?? '';
    if (!validPackage(Format.apk, package)) throw Refused('The app does not have a valid package name.');
    info.package = info.name = package;
    info.version = clean(manifest['versionName'], 40);
    info.installedSize = entries.fold(0, (a, e) => a + e.size);
    final block = directory >= 16 && latin1.decode(readAt(f, directory - 16, 16)) == 'APK Sig Block 42';
    final jar = entries.any((e) => RegExp(r'^META-INF/[^/]+\.(RSA|DSA|EC)$').hasMatch(e.name));
    info.signature = block || jar ? 'Signed. Android checks the signature when installing.' : 'Not signed: Android will reject it.';
  } finally {
    f.closeSync();
  }
}
