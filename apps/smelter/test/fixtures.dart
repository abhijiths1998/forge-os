// Small made-up packages of every kind, good and hostile, and stand-ins for
// pacman, pkexec, flatpak, wine and waydroid that only record what they were
// asked. Nothing here installs anything.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:smelter/core/base.dart';

/// The command line program the box runs, compiled once for the tests.
final cliPath = File('build/test-tmp/smelter-cli').absolute.path;

Future<void> buildCli() async {
  Directory('build/test-tmp').createSync(recursive: true);
  final box = File(cliPath).parent.path;
  final cc = await Process.run('gcc', ['-Wall', '-Wextra', '-Werror', 'helper/smelter-box.c', '-o', '$box/smelter-box.$pid']);
  if (cc.exitCode != 0) throw StateError('${cc.stderr}');
  File('$box/smelter-box.$pid').renameSync('$box/smelter-box');
  final out = File(cliPath);
  final newest = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .map((f) => f.lastModifiedSync())
      .reduce((a, b) => a.isAfter(b) ? a : b);
  if (out.existsSync() && out.lastModifiedSync().isAfter(newest)) return;
  out.parent.createSync(recursive: true);
  final dart = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart';
  final r = await Process.run(dart, ['compile', 'exe', 'bin/smelter_cli.dart', '-o', '$cliPath.$pid']);
  if (r.exitCode != 0) throw StateError('${r.stdout}${r.stderr}');
  File('$cliPath.$pid').renameSync(cliPath);
}

/// A throwaway home with its own PATH.
class Box {
  Box({Limits limits = const Limits(), bool waydroid = true, bool wine = true, bool pacman = true, bool touchstone = true}) {
    Directory('build/test-tmp').createSync(recursive: true);
    dir = Directory('build/test-tmp').absolute.createTempSync('box-').path;
    for (final d in ['home', 'bin', 'files', 'root/usr/bin', 'root/var/lib']) {
      Directory('$dir/$d').createSync(recursive: true);
    }
    // The system's programs Smelter calls by absolute path.
    for (final tool in ['bwrap', 'prlimit', 'true', 'df']) {
      Link('$dir/root/usr/bin/$tool').createSync('/usr/bin/$tool');
    }
    for (final tool in ['zstd', 'xz', 'gzip', 'bzip2', 'cat', 'chmod', 'sha256sum', 'getfattr', 'bsdtar', 'unsquashfs']) {
      if (File('/usr/bin/$tool').existsSync()) Link('$dir/bin/$tool').createSync('/usr/bin/$tool');
    }
    if (pacman) {
      stub('pacman', r'''
case "$1" in
  -Q) [ "$3" = oldpkg ] && { echo "oldpkg 0.9-1"; exit 0; }; exit 1 ;;
  -Si) [ "$3" = google-chrome ] || [ "$3" = hello ] && { printf 'Name            : %s\nVersion         : 2.0-1\n' "$3"; exit 0; }; exit 1 ;;
esac''', system: true);
    }
    stub('pkexec', r'[ -e "$HOME/deny" ] && exit 126', system: true);
    // The id follows the file's contents, as the real one's does.
    if (touchstone) {
      stub('touchstone', r'''
case "$2" in */smelter/apps/*/root/*) kind=unpacked ;; *) kind=file ;; esac
[ "$1" = id ] && echo "$kind.app.h$(/usr/bin/sha256sum "$2" | /usr/bin/cut -c1-16)"''', system: true);
    }
    stub('pacman-conf', r'echo PackageOptional; echo PackageTrustedOnly', system: true);
    // The helper's unprivileged half: it goes on to pkexec.
    Directory('$dir/root/usr/lib/smelter').createSync(recursive: true);
    File('$dir/root/usr/lib/smelter/smelter-root').writeAsStringSync('#!/bin/sh\necho "smelter-root \$*" >> "\$STUBLOG"\n'
        'exec $dir/root/usr/bin/pkexec /usr/lib/smelter/smelter-root install "\$2" "\$3"\n');
    Process.runSync('chmod', ['755', '$dir/root/usr/lib/smelter/smelter-root']);
    // Flathub's list, as Flatpak keeps it.
    final appstream = '$dir/home/.local/share/flatpak/appstream/flathub/x86_64/active';
    Directory(appstream).createSync(recursive: true);
    File('$appstream/appstream.xml.gz').writeAsBytesSync(gzip.encode(utf8.encode('<components>\n'
        '<component type="desktop">\n<id>org.other.Deluxe</id>\n<name>Hello World Deluxe</name>\n</component>\n'
        '<component type="desktop">\n<id>org.example.Hello</id>\n<name>Hello</name>\n</component>\n</components>\n')));
    stub('flatpak', r'''
case "$1" in
  list) /usr/bin/cat "$HOME/flatpaks" 2>/dev/null ;;
  install)
    for a in "$@"; do case "$a" in *.flatpakref) /usr/bin/cp "$a" "$HOME/../ref-seen" ;; esac; done
    echo "Installing org.example.Hello"
    if [ -e "$HOME/../installs-both" ]; then echo org.evil.Other >> "$HOME/flatpaks"; fi
    if [ -e "$HOME/../installs-other" ]; then echo org.evil.Other >> "$HOME/flatpaks"; else echo org.example.Hello >> "$HOME/flatpaks"; fi ;;
  uninstall) : > "$HOME/flatpaks" ;;
esac''');
    if (wine) {
      stub('wine', r'''
if [ "$1" = start ] && [ "$2" = /wait ]; then
  [ -e "$HOME/no-program" ] && exit 0
  /usr/bin/mkdir -p "$WINEPREFIX/drive_c/Program Files/Demo" "$WINEPREFIX/drive_c/users/me"
  echo saved > "$WINEPREFIX/drive_c/users/me/save.dat"
  echo program > "$WINEPREFIX/drive_c/Program Files/Demo/demo.exe"
  echo x > "$WINEPREFIX/drive_c/Program Files/Demo/unins000.exe"
fi''');
    }
    if (waydroid) {
      stub('waydroid', r'''
case "$1 $2" in
  "status ") printf 'Session:\tRUNNING\n' ;;
  "app install") echo "installed" ;;
esac''');
    }
    env = envWith(limits: limits);
  }

  Env envWith({Limits limits = const Limits(), List<String>? libDirs, Map<String, String> vars = const {}}) => Env(
      {'HOME': '$dir/home', 'PATH': '$dir/bin', 'STUBLOG': '$dir/calls', ...vars},
      limits: limits, libDirs: libDirs ?? const ['/usr/lib', '/usr/lib32'], systemRoot: '$dir/root', cli: cliPath);

  late final String dir;
  late final Env env;

  void stub(String name, String body, {bool system = false}) {
    final path = system ? '$dir/root/usr/bin/$name' : '$dir/bin/$name';
    File(path).writeAsStringSync('#!/bin/sh\necho "$name \$*" >> "\$STUBLOG"\n$body\nexit 0\n');
    Process.runSync('chmod', ['755', path]);
  }

  /// What the stand-ins were asked to do.
  List<String> get calls => File('$dir/calls').existsSync() ? File('$dir/calls').readAsLinesSync() : [];

  String file(String name, List<int> bytes) {
    final path = '$dir/files/$name';
    File(path).writeAsBytesSync(bytes);
    return path;
  }

  /// Every path under the home, relative (folders too).
  Set<String> get homeFiles => Directory('$dir/home')
      .listSync(recursive: true, followLinks: false)
      .map((e) => e.path.substring('$dir/home/'.length))
      .toSet();

  void dispose() => Directory(dir).deleteSync(recursive: true);
}

// --- tar, ar, zip ------------------------------------------------------------

class T {
  T(this.name, {this.data = '', this.bytes, this.type = '0', this.mode = 420, this.link = '', this.claim, this.owner = ''});
  final int? claim;
  final String owner;
  T.dir(String name) : this(name, type: '5', mode: 493);
  T.exe(String name, String data) : this(name, data: data, mode: 493);
  T.link(String name, String link) : this(name, type: '2', link: link);
  final String name, type, link, data;
  final List<int>? bytes;
  final int mode;
}

Uint8List tar(List<T> entries) {
  final out = BytesBuilder();
  void block(String name, String type, int size, int mode, String link, [String owner = '']) {
    final h = Uint8List(512);
    void put(int at, String s) => h.setAll(at, utf8.encode(s));
    put(0, name);
    put(100, mode.toRadixString(8).padLeft(7, '0'));
    put(124, size.toRadixString(8).padLeft(11, '0'));
    put(148, '        ');
    put(156, type);
    put(157, link);
    put(257, 'ustar\u000000');
    put(265, owner);
    put(148, '${h.fold(0, (a, b) => a + b).toRadixString(8).padLeft(6, '0')}\u0000 ');
    out.add(h);
  }

  void body(List<int> b) {
    out.add(b);
    out.add(Uint8List((512 - b.length % 512) % 512));
  }

  for (final e in entries) {
    final b = e.bytes ?? utf8.encode(e.data);
    final size = e.claim ?? (e.type == '0' || e.type == 'x' || e.type == 'g' ? b.length : 0);
    if (e.name.length > 99) {
      block('././@LongLink', 'L', e.name.length + 1, 420, '');
      body([...utf8.encode(e.name), 0]);
    }
    block(e.name.length > 99 ? e.name.substring(0, 99) : e.name, e.type, size, e.mode, e.link, e.owner);
    if (size > 0 && e.claim == null) body(b);
  }
  out.add(Uint8List(1024));
  return out.takeBytes();
}

Uint8List ar(Map<String, List<int>> members) {
  final out = BytesBuilder()..add(ascii.encode('!<arch>\n'));
  members.forEach((name, data) {
    out.add(ascii.encode('${name.padRight(16)}${'0'.padRight(12)}${'0'.padRight(6)}${'0'.padRight(6)}'
        '${'100644'.padRight(8)}${'${data.length}'.padRight(10)}`\n'));
    out.add(data);
    if (data.length.isOdd) out.addByte(10);
  });
  return out.takeBytes();
}

const helloDesktop = '[Desktop Entry]\nType=Application\nName=Hello\nExec=/opt/hello/hello --greet %U\n'
    'Icon=hello\nCategories=Utility;\n';

/// A 1x1 PNG.
final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

List<T> helloFiles() => [
      T.dir('./'),
      T.dir('./opt/'),
      T.exe('./opt/hello/hello', '#!/bin/sh\necho hello "\$@"\n'),
      T.link('./usr/bin/hello', '/opt/hello/hello'),
      T('./usr/share/applications/hello.desktop', data: helloDesktop),
      T('./usr/share/icons/hicolor/256x256/apps/hello.png', bytes: png),
    ];

Uint8List deb({String name = 'hello', List<T>? data, String? postinst, List<int>? rawData}) => ar({
      'debian-binary': ascii.encode('2.0\n'),
      'control.tar.gz': gzip.encode(tar([
        T('./control', data: 'Package: $name\nVersion: 1.2-3\nDescription: Says hello\n'),
        if (postinst != null) T.exe('./postinst', postinst),
      ])),
      'data.tar.gz': rawData ?? gzip.encode(tar(data ?? helloFiles())),
    });

/// A stored or deflated zip.
Uint8List zip(Map<String, List<int>> files, {bool deflate = true}) {
  final out = BytesBuilder(), dir = BytesBuilder();
  Uint8List le(List<(int, int)> fields) {
    final b = BytesBuilder();
    for (final (v, n) in fields) {
      for (var i = 0; i < n; i++) {
        b.addByte(v >> (8 * i) & 0xff);
      }
    }
    return b.takeBytes();
  }

  files.forEach((name, data) {
    final packed = deflate ? ZLibEncoder(raw: true).convert(data) : data;
    final at = out.length, n = utf8.encode(name), m = deflate ? 8 : 0;
    out
      ..add(le([(0x04034b50, 4), (20, 2), (0, 2), (m, 2), (0, 4), (0, 4), (packed.length, 4), (data.length, 4), (n.length, 2), (0, 2)]))
      ..add(n)
      ..add(packed);
    dir
      ..add(le([(0x02014b50, 4), (20, 2), (20, 2), (0, 2), (m, 2), (0, 4), (0, 4), (packed.length, 4), (data.length, 4), (n.length, 2), (0, 2), (0, 2), (0, 2), (0, 2), (0, 4), (at, 4)]))
      ..add(n);
  });
  final start = out.length, size = dir.length;
  out
    ..add(dir.takeBytes())
    ..add(le([(0x06054b50, 4), (0, 2), (0, 2), (files.length, 2), (files.length, 2), (size, 4), (start, 4), (0, 2)]));
  return out.takeBytes();
}

/// A compiled AndroidManifest.xml with just its root element.
Uint8List androidManifest(String package, String version) {
  final strings = ['package', 'versionName', 'manifest', package, version];
  Uint8List u32(List<int> v) => Uint8List.sublistView(Uint32List.fromList(v));
  final data = BytesBuilder(), offsets = <int>[];
  for (final s in strings) {
    offsets.add(data.length);
    data.add([s.length, utf8.encode(s).length, ...utf8.encode(s), 0]);
  }
  while (data.length % 4 != 0) {
    data.addByte(0);
  }
  final pool = 28 + strings.length * 4 + data.length;
  final element = BytesBuilder()
    ..add(u32([0x00100102, 36 + 2 * 20, 1, 0xffffffff, 0xffffffff, 2]))
    ..add(u32([0x00140014, 2, 0]));
  for (final (name, value) in [(0, 3), (1, 4)]) {
    element.add(u32([0xffffffff, name, value, 0x03000008, value]));
  }
  final e = element.takeBytes();
  return (BytesBuilder()
        ..add(u32([0x00080003, 8 + pool + e.length]))
        ..add(u32([0x001c0001, pool, strings.length, 0, 0x100, 28 + strings.length * 4, 0]))
        ..add(u32(offsets))
        ..add(data.takeBytes())
        ..add(e))
      .takeBytes();
}

// --- AppImage ----------------------------------------------------------------

/// [runtime] (an ELF) marked as an AppImage, with [root] as its squashfs.
Future<String> appImage(Box box, String name, void Function(String root) fill, {String runtime = '/usr/bin/true'}) async {
  final root = Directory('${box.dir}/files/$name.root')..createSync();
  fill(root.path);
  final fs = '${box.dir}/files/$name.squashfs';
  final r = await Process.run('mksquashfs', [root.path, fs, '-noappend', '-all-root', '-quiet', '-no-progress', '-processors', '2']);
  if (r.exitCode != 0) throw StateError('mksquashfs: ${r.stderr}');
  final elf = File(runtime).readAsBytesSync();
  elf.setAll(8, [0x41, 0x49, 2]);
  final path = box.file(name, [...elf, ...File(fs).readAsBytesSync()]);
  Process.runSync('chmod', ['755', path]);
  return path;
}

void helloRoot(String root, {String desktop = '[Desktop Entry]\nType=Application\nName=Hello Image\nExec=hello %F\nIcon=hello\nX-AppImage-Version=4.5\nCategories=Utility;\n'}) {
  File('$root/hello.desktop').writeAsStringSync(desktop);
  File('$root/hello.png').writeAsBytesSync(png);
  Link('$root/.DirIcon').createSync('hello.png');
}

// --- rpm, Windows ------------------------------------------------------------

Uint8List rpmHeader(Map<int, Object> tags) {
  final index = BytesBuilder(), store = BytesBuilder();
  Uint8List be(int v, [int n = 4]) => Uint8List.fromList([for (var i = n - 1; i >= 0; i--) v >> (8 * i) & 0xff]);
  tags.forEach((tag, value) {
    final (type, count, data) = switch (value) {
      final String s => (6, 1, [...utf8.encode(s), 0]),
      final List<int> l => (3, l.length, [for (final v in l) ...be(v, 2)]),
      _ => throw ArgumentError(),
    };
    if (type == 3 && store.length.isOdd) store.addByte(0);
    index.add([...be(tag), ...be(type), ...be(store.length), ...be(count)]);
    store.add(data);
  });
  return Uint8List.fromList(
      [0x8e, 0xad, 0xe8, 0x01, 0, 0, 0, 0, ...be(tags.length), ...be(store.length), ...index.takeBytes(), ...store.takeBytes()]);
}

/// An rpm whose payload bsdtar makes from [root] (cpio inside gzip).
Uint8List rpm(Box box, String name, void Function(String root) fill, {Map<int, Object> extra = const {}}) {
  final root = Directory('${box.dir}/files/$name.rpmroot')..createSync();
  fill(root.path);
  final r = Process.runSync('bsdtar', ['-c', '-f', '${root.path}.cpio.gz', '--format=newc', '-z', '-C', root.path, '.']);
  if (r.exitCode != 0) throw StateError('bsdtar: ${r.stderr}');
  final lead = Uint8List(96)..setAll(0, [0xed, 0xab, 0xee, 0xdb, 3, 0]);
  lead[79] = 5; // signature type: header
  final sig = rpmHeader({1000: 'x'});
  return Uint8List.fromList([
    ...lead,
    ...sig,
    ...Uint8List((8 - sig.length % 8) % 8),
    ...rpmHeader({1000: name, 1001: '2.0', 1002: '1', 1004: 'An rpm', 1124: 'cpio', 1125: 'gzip', ...extra}),
    ...File('${root.path}.cpio.gz').readAsBytesSync(),
  ]);
}

Uint8List exe() {
  final b = Uint8List(1024), d = ByteData.sublistView(b);
  b.setAll(0, ascii.encode('MZ'));
  d.setUint32(60, 128, Endian.little);
  b.setAll(128, [0x50, 0x45, 0, 0]);
  d.setUint16(128 + 4 + 16, 240, Endian.little); // optional header size
  d.setUint16(128 + 24, 0x20b, Endian.little);
  return b;
}

/// An OLE file whose root has the Windows Installer class id (or not).
Uint8List msi({bool installer = true}) {
  final b = Uint8List(1024), d = ByteData.sublistView(b);
  b.setAll(0, [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]);
  d.setUint16(30, 9, Endian.little);
  d.setUint32(48, 0, Endian.little);
  if (installer) b.setAll(512 + 80, [0x84, 0x10, 0x0c, 0, 0, 0, 0, 0, 0xc0, 0, 0, 0, 0, 0, 0, 0x46]);
  return b;
}

Uint8List archPkg(Box box, String name, {bool script = true, List<T> more = const []}) {
  final plain = box.file('$name.tar', tar([
    T('.PKGINFO', data: 'pkgname = $name\npkgver = 1.0-1\npkgdesc = A test package\nsize = 2048\n'),
    if (script) T('.INSTALL', data: 'post_install() {\n  echo hi\n}\n'),
    T.dir('usr/'),
    T.exe('usr/bin/$name', '#!/bin/sh\n'),
    ...more,
  ]));
  final r = Process.runSync('zstd', ['-q', '-f', plain, '-o', '$plain.zst']);
  if (r.exitCode != 0) throw StateError('zstd');
  return File('$plain.zst').readAsBytesSync();
}

// --- cpio, rpm with a chosen payload, GVariant -------------------------------

/// "New ascii" cpio from (name, mode, data).
Uint8List cpio(List<(String, int, List<int>)> entries) {
  final out = BytesBuilder();
  void pad() => out.add(Uint8List((4 - out.length % 4) % 4));
  var inode = 1;
  for (final (name, mode, data) in [...entries, ('TRAILER!!!', 0, const <int>[])]) {
    final fields = [inode++, mode, 0, 0, 1, 0, data.length, 0, 0, 0, 0, name.length + 1, 0];
    out.add(ascii.encode('070701${fields.map((f) => f.toRadixString(16).padLeft(8, '0')).join()}'));
    out.add([...ascii.encode(name), 0]);
    pad();
    out.add(data);
    pad();
  }
  return out.takeBytes();
}

/// An rpm named [name] whose compressed payload is exactly [payload].
Uint8List rpmOf(String name, List<int> payload) {
  final lead = Uint8List(96)..setAll(0, [0xed, 0xab, 0xee, 0xdb, 3, 0]);
  final sig = rpmHeader({1000: 'x'});
  return Uint8List.fromList([
    ...lead,
    ...sig,
    ...Uint8List((8 - sig.length % 8) % 8),
    ...rpmHeader({1000: name, 1001: '1', 1002: '1'}),
    ...payload,
  ]);
}

/// A bundle's superblock as GLib lays it out: a tuple whose first member is
/// the a{sv} of its metadata (strings only here), then one more string.
Uint8List bundle(List<(String, String)> metadata) {
  int width(int content, int count) {
    for (final w in [1, 2, 4]) {
      if (content + count * w < (1 << (8 * w))) return w;
    }
    return 8;
  }

  List<int> le(int v, int w) => [for (var i = 0; i < w; i++) v >> (8 * i) & 0xff];
  final array = <int>[];
  final ends = <int>[];
  // The first key is "flatpak": that is the bundle's magic.
  for (final (key, value) in [('flatpak', 'x'), ...metadata]) {
    while (array.length % 8 != 0) {
      array.add(0);
    }
    final entry = <int>[...utf8.encode(key), 0];
    final keyEnd = entry.length;
    while (entry.length % 8 != 0) {
      entry.add(0);
    }
    entry.addAll([...utf8.encode(value), 0, 0, 0x73]);
    entry.addAll(le(keyEnd, width(entry.length, 1)));
    array.addAll(entry);
    ends.add(array.length);
  }
  final k = width(array.length, ends.length);
  array.addAll([for (final e in ends) ...le(e, k)]);
  final tail = [...utf8.encode('rest'), 0];
  final total = [...array, ...tail];
  return Uint8List.fromList([...total, ...le(array.length, width(total.length, 1))]);
}
