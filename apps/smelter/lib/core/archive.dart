// Readers for the containers packages come in. They parse the bytes themselves
// (or decompress with a byte cap), so nothing from a file is ever written
// anywhere before its paths, types and sizes have been checked.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'base.dart';

Uint8List readAt(RandomAccessFile f, int offset, int length) {
  if (offset < 0 || length < 0 || offset + length > f.lengthSync()) throw Refused('The file is cut short or damaged.');
  f.setPositionSync(offset);
  final b = f.readSync(length);
  if (b.length != length) throw Refused('The file is cut short or damaged.');
  return b;
}

int _be32(Uint8List b, int o) => ByteData.sublistView(b, o, o + 4).getUint32(0);
int _le16(Uint8List b, int o) => ByteData.sublistView(b, o, o + 2).getUint16(0, Endian.little);
int _le32(Uint8List b, int o) => ByteData.sublistView(b, o, o + 4).getUint32(0, Endian.little);

bool hasMagic(List<int> b, List<int> magic, [int at = 0]) {
  if (b.length < at + magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (b[at + i] != magic[i]) return false;
  }
  return true;
}

String _text(List<int> b) {
  final end = b.indexOf(0);
  return utf8.decode(end < 0 ? b : b.sublist(0, end), allowMalformed: true);
}

// --- decompression -----------------------------------------------------------

/// The decompressor for a stream starting with [head], or null for plain data.
String? compressorOf(List<int> head) {
  if (hasMagic(head, [0x1f, 0x8b])) return 'gzip';
  if (hasMagic(head, [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00])) return 'xz';
  if (hasMagic(head, [0x28, 0xb5, 0x2f, 0xfd])) return 'zstd';
  if (hasMagic(head, [0x42, 0x5a, 0x68])) return 'bzip2';
  return null;
}

/// Writes [tool]'s output to [out], stopping as soon as a limit is passed.
/// The tool reads bytes [start, end) of [input] on stdin, or nothing.
Future<void> pipeCapped(Env env, String tool, List<String> args, File out,
    {File? input, int start = 0, int? end, required int packed}) async {
  final p = await Process.start(env.need(tool), args,
      environment: {...env.vars, 'LC_ALL': 'C.UTF-8'}, includeParentEnvironment: false);
  final feed = () async {
    try {
      if (input != null) await p.stdin.addStream(input.openRead(start, end));
      await p.stdin.close();
    } catch (_) {
      // The tool stopped reading; its exit code says why.
    }
  }();
  unawaited(p.stderr.drain<void>());
  var late = false, total = 0;
  final timer = Timer(env.limits.time, () {
    late = true;
    p.kill(ProcessSignal.sigkill);
  });
  final sink = out.openSync(mode: FileMode.write);
  try {
    await for (final data in p.stdout) {
      total += data.length;
      // Headers and padding come on top of the files themselves.
      env.limits.check(total > (1 << 20) ? total - (1 << 20) : 0, packed);
      sink.writeFromSync(data);
    }
  } catch (_) {
    p.kill(ProcessSignal.sigkill);
    rethrow;
  } finally {
    sink.closeSync();
    timer.cancel();
  }
  final code = await p.exitCode;
  await feed;
  if (late) throw Refused('Unpacking took too long.');
  if (code == -9 || code == -15) throw Refused(stoppedEarly);
  if (code != 0) throw Refused('The archive is damaged ($tool could not read it).');
}

// --- tar ---------------------------------------------------------------------

enum Kind { file, dir, symlink, hardlink, device }

class Entry {
  Entry(this.path, this.kind,
      {this.size = 0, this.mode = 420, this.link = '', this.offset = 0, this.owned = false, this.caps = false});

  /// Belongs to someone other than root; carries file capabilities.
  bool owned, caps;
  String path;
  final Kind kind;
  final int size;
  final int mode;
  String link;

  /// Where the contents are in the tar.
  final int offset;

  bool get setuid => kind == Kind.file && mode & 0xc00 != 0;
}

List<Entry> readTar(File file, Limits limits) {
  final f = file.openSync();
  try {
    final length = f.lengthSync();
    final out = <Entry>[];
    var at = 0, total = 0;
    String? longName, longLink;
    int? paxSize;
    var pax = const <String, String>{};
    final seen = <String>{};
    final clock = Stopwatch()..start();
    int number(Uint8List h, int o, int n) {
      if (h[o] & 0x80 != 0) {
        var v = h[o] & 0x3f;
        for (var i = 1; i < n; i++) {
          v = (v << 8) | h[o + i];
          if (v > limits.maxTotal) throw Refused('It unpacks to more than ${sizeText(limits.maxTotal)}.');
        }
        return v;
      }
      final s = _text(Uint8List.sublistView(h, o, o + n)).trim();
      if (s.isEmpty) return 0;
      return int.tryParse(s, radix: 8) ?? (throw Refused('The archive has a broken header.'));
    }

    while (at + 512 <= length) {
      final h = readAt(f, at, 512);
      at += 512;
      if (h.every((b) => b == 0)) break;
      var sum = 0;
      for (var i = 0; i < 512; i++) {
        sum += i >= 148 && i < 156 ? 32 : h[i];
      }
      if (sum != number(h, 148, 8)) throw Refused('The archive has a broken header.');
      final type = String.fromCharCode(h[156] == 0 ? 0x30 : h[156]);
      if (!'01234567LKx'.contains(type)) {
        // Global pax headers, sparse files and the rest: readers disagree on them.
        throw Refused('The archive uses a feature Smelter will not guess at (${clean(type, 4)}).');
      }
      final extension = 'LKx'.contains(type);
      if (extension && paxSize != null) throw Refused('The archive has a broken header.');
      final size = paxSize ?? number(h, 124, 12);
      // A link or folder with contents would hide the entry that follows.
      if ('123456'.contains(type) && (size != 0 || number(h, 124, 12) != 0)) {
        throw Refused('The archive has a link or folder that claims to have contents.');
      }
      if (size < 0 || at + size > length) throw Refused('The archive is cut short or damaged.');
      final next = at + (size + 511) ~/ 512 * 512;
      if (extension) {
        if (size > 1 << 20 || !seen.add(type)) throw Refused('The archive has a broken header.');
        final data = readAt(f, at, size);
        if (type == 'L') longName = _text(data);
        if (type == 'K') longLink = _text(data);
        if (type == 'x') {
          final records = paxRecords(data);
          pax = records;
          longName = records['path'] ?? longName;
          longLink = records['linkpath'] ?? longLink;
          final claimed = records['size'];
          if (claimed != null) {
            paxSize = int.tryParse(claimed) ?? (throw Refused('The archive has a broken header.'));
          }
        }
        at = next;
        continue;
      }
      var name = longName ?? _text(Uint8List.sublistView(h, 0, 100));
      if (longName == null && hasMagic(h, ascii.encode('ustar\u0000'), 257)) {
        final prefix = _text(Uint8List.sublistView(h, 345, 500));
        if (prefix.isNotEmpty) name = '$prefix/$name';
      }
      final kind = switch (type) {
        '1' => Kind.hardlink,
        '2' => Kind.symlink,
        '3' || '4' || '6' => Kind.device,
        '5' => Kind.dir,
        _ => Kind.file,
      };
      total += kind == Kind.file ? size : 0;
      if (total > limits.maxTotal) throw Refused('It unpacks to more than ${sizeText(limits.maxTotal)}.');
      final ustar = hasMagic(h, ascii.encode('ustar'), 257);
      bool other(String id, String name, int at, int nameAt) {
        final n = pax[id] != null ? int.tryParse(pax[id]!) : number(h, at, 8);
        final s = pax[name] ?? (ustar ? _text(Uint8List.sublistView(h, nameAt, nameAt + 32)) : '');
        return n != 0 || (s.isNotEmpty && s != 'root');
      }

      out.add(Entry(name, kind,
          owned: other('uid', 'uname', 108, 265) || other('gid', 'gname', 116, 297),
          caps: pax.keys.any((k) => k.endsWith('.xattr.security.capability')),
          size: kind == Kind.file ? size : 0,
          mode: number(h, 100, 8) & 0xfff,
          link: longLink ?? _text(Uint8List.sublistView(h, 157, 257)),
          offset: at));
      if (out.length > limits.maxFiles) throw Refused('It has more than ${limits.maxFiles} files.');
      if (clock.elapsed > limits.time) throw Refused('Reading it took too long.');
      longName = longLink = null;
      paxSize = null;
      pax = const {};
      seen.clear();
      at = next;
    }
    return out;
  } finally {
    f.closeSync();
  }
}

/// The pax keys that only describe a file. Anything else (GNU.sparse.name
/// renames the file for some readers) is refused.
const _paxKeys = {
  'path', 'linkpath', 'size', 'mtime', 'atime', 'ctime', 'uid', 'gid', 'uname', 'gname', 'charset', 'comment',
  'hdrcharset', 'SCHILY.fflags', 'SCHILY.dev', 'SCHILY.ino', 'SCHILY.nlink', 'LIBARCHIVE.creationtime',
};

/// "length key=value\n" records.
Map<String, String> paxRecords(Uint8List data) {
  final out = <String, String>{}, raw = <String, String>{};
  Never broken() => throw Refused('The archive has a broken extended header.');
  var i = 0;
  while (i < data.length) {
    final space = data.indexOf(32, i);
    if (space < 0 || space - i > 9) broken();
    final n = int.tryParse(ascii.decode(data.sublist(i, space), allowInvalid: true));
    if (n == null || n <= space - i + 2 || i + n > data.length || data[i + n - 1] != 10) broken();
    final record = data.sublist(space + 1, i + n - 1);
    final eq = record.indexOf(61);
    if (eq <= 0) broken();
    final key = utf8.decode(record.sublist(0, eq), allowMalformed: true);
    if (!_paxKeys.contains(key) && !key.startsWith('SCHILY.xattr.') && !key.startsWith('LIBARCHIVE.xattr.')) {
      throw Refused('The archive uses an extended header Smelter does not accept (${clean(key, 60)}).');
    }
    final value = latin1.decode(record.sublist(eq + 1));
    // bsdtar, which converts packages to this, writes a file's capabilities
    // twice. The same again says nothing new; two answers are refused.
    if ((raw[key] ??= value) != value) broken();
    out[key] = utf8.decode(record.sublist(eq + 1), allowMalformed: true);
    i += n;
  }
  return out;
}

const maxPath = 4096, maxDepth = 64;

/// "./usr/bin/x" to "usr/bin/x"; anything that could land elsewhere is refused.
String safePath(String raw) {
  checkLength(raw);
  if (raw.startsWith('/')) throw Refused('It contains an absolute path (${clean(raw, 80)}).');
  final parts = <String>[];
  for (final p in raw.split('/')) {
    if (p == '..') throw Refused('It tries to write outside its own folder (${clean(raw, 80)}).');
    if (p.isNotEmpty && p != '.') parts.add(p);
  }
  if (raw.contains(RegExp(r'[\x00-\x1f\x7f]'))) throw Refused('It contains a file name with control characters.');
  return parts.join('/');
}

void checkLength(String path) {
  if (path.length > maxPath || utf8.encode(path).length > maxPath || '/'.allMatches(path).length > maxDepth) {
    throw Refused('It has a path or link that is absurdly long or deep.');
  }
}

/// The entries by path, checked: no escaping paths or links, no device files,
/// no duplicates. Absolute links to files the package doesn't bring are left
/// out (and listed in [dropped]).
Map<String, Entry> checkTree(List<Entry> entries, {List<String>? dropped}) {
  final tree = <String, Entry>{};
  for (final e in entries) {
    e.path = safePath(e.path);
    if (e.path.isEmpty) continue;
    if (e.kind == Kind.device) throw Refused('It contains a device file (${clean(e.path, 80)}).');
    final old = tree[e.path];
    if (old != null && !(old.kind == Kind.dir && e.kind == Kind.dir)) {
      throw Refused('It lists ${clean(e.path, 80)} twice.');
    }
    tree[e.path] = e;
  }
  final dirs = <String>{};
  for (final path in tree.keys) {
    var i = path.lastIndexOf('/');
    while (i > 0) {
      final dir = path.substring(0, i);
      final d = tree[dir];
      if (d != null && d.kind != Kind.dir) throw Refused('It puts files inside ${clean(dir, 80)}, which is not a folder.');
      if (!dirs.add(dir)) break;
      i = dir.lastIndexOf('/');
    }
  }
  for (final e in tree.values.toList()) {
    if (e.kind == Kind.hardlink || e.kind == Kind.symlink) checkLength(e.link);
    if (e.kind == Kind.hardlink) {
      final target = tree[safePath(e.link)];
      if (target == null || target.kind != Kind.file) throw Refused('It has a hard link leading outside the package.');
      e.link = target.path;
    }
    if (e.kind != Kind.symlink) continue;
    if (e.link.startsWith('/')) {
      final target = e.link.substring(1);
      if (!tree.containsKey(target) && !dirs.contains(target)) {
        tree.remove(e.path);
        dropped?.add(e.path);
        continue;
      }
      e.link = '${'../' * (e.path.split('/').length - 1)}$target';
    }
    if (resolve(tree, e.path) == null) {
      throw Refused('It has a link leading outside the package (${clean(e.path, 80)}).');
    }
  }
  return tree;
}

/// Follows links the way the kernel would, inside the package only. Null when
/// the path climbs out of it or loops.
String? resolve(Map<String, Entry> tree, String path) {
  var todo = path.split('/');
  final done = <String>[];
  var hops = 0;
  while (todo.isNotEmpty) {
    final part = todo.removeAt(0);
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (done.isEmpty) return null;
      done.removeLast();
      continue;
    }
    done.add(part);
    final e = tree[done.join('/')];
    if (e != null && e.kind == Kind.symlink) {
      if (++hops > 40 || e.link.startsWith('/')) return null;
      done.removeLast();
      todo = [...e.link.split('/'), ...todo];
      if (todo.length + done.length > 4 * maxDepth) return null;
    }
  }
  return done.join('/');
}

Uint8List readEntry(File tar, Entry e, [int cap = 1 << 20]) {
  if (e.size > cap) throw Refused('${clean(e.path, 80)} is far larger than it should be.');
  final f = tar.openSync();
  try {
    return readAt(f, e.offset, e.size);
  } finally {
    f.closeSync();
  }
}

/// Writes the checked entries [wanted] under [dest]: folders and files first,
/// links last, so nothing is ever written through a link. Returns the files
/// still to be marked executable (see [markExecutables]).
List<String> unpack(File tar, Map<String, Entry> tree, Iterable<Entry> wanted, String dest,
    {void Function(double)? progress}) {
  final list = wanted.toList();
  final executables = <String>[];
  final f = tar.openSync();
  try {
    var i = 0;
    for (final e in list) {
      if (++i % 50 == 0) progress?.call(i / list.length);
      final to = '$dest/${e.path}';
      if (e.kind == Kind.dir) Directory(to).createSync(recursive: true);
      if (e.kind != Kind.file && e.kind != Kind.hardlink) continue;
      final from = e.kind == Kind.hardlink ? tree[e.link]! : e;
      File(to).parent.createSync(recursive: true);
      final out = File(to).openSync(mode: FileMode.write);
      try {
        f.setPositionSync(from.offset);
        var left = from.size;
        while (left > 0) {
          final chunk = f.readSync(min(left, 1 << 20));
          if (chunk.isEmpty) throw Refused('The archive is cut short or damaged.');
          out.writeFromSync(chunk);
          left -= chunk.length;
        }
      } finally {
        out.closeSync();
      }
      // Only ever 755: never setuid, setgid or writable by others.
      if (from.mode & 0x49 != 0) executables.add(to);
    }
    for (final e in list) {
      if (e.kind != Kind.symlink) continue;
      File('$dest/${e.path}').parent.createSync(recursive: true);
      Link('$dest/${e.path}').createSync(e.link);
    }
  } finally {
    f.closeSync();
  }
  return executables;
}

Future<void> markExecutables(Env env, List<String> files) async {
  for (var i = 0; i < files.length; i += 200) {
    final r = await env.run('chmod', ['755', '--', ...files.sublist(i, min(i + 200, files.length))]);
    if (r.exitCode != 0) throw Refused('Could not mark the program as runnable.');
  }
}

// --- ar (.deb) ---------------------------------------------------------------

/// Member name to (offset, size).
Map<String, (int, int)> readAr(RandomAccessFile f) {
  final out = <String, (int, int)>{};
  var at = 8;
  final length = f.lengthSync();
  while (at + 60 <= length) {
    final h = readAt(f, at, 60);
    if (h[58] != 0x60 || h[59] != 0x0a) throw Refused('The package is damaged (bad member header).');
    var name = ascii.decode(h.sublist(0, 16), allowInvalid: true).trim();
    if (name.endsWith('/')) name = name.substring(0, name.length - 1);
    final size = int.tryParse(ascii.decode(h.sublist(48, 58), allowInvalid: true).trim());
    at += 60;
    if (size == null || size < 0 || at + size > length) throw Refused('The package is cut short or damaged.');
    out[name] = (at, size);
    at += size + (size & 1);
    if (out.length > 16) throw Refused('The package has unexpected parts.');
  }
  return out;
}

// --- zip (.apk) --------------------------------------------------------------

class ZipEntry {
  ZipEntry(this.name, this.method, this.packed, this.size, this.offset);
  final String name;
  final int method, packed, size, offset;
}

/// The central directory, and where it starts.
(List<ZipEntry>, int) readZip(RandomAccessFile f, Limits limits) {
  final length = f.lengthSync();
  final tailLength = min(length, 65557);
  final tail = readAt(f, length - tailLength, tailLength);
  var end = -1;
  for (var i = tail.length - 22; i >= 0; i--) {
    if (_le32(tail, i) == 0x06054b50) {
      end = i;
      break;
    }
  }
  if (end < 0) throw Refused('The zip file is cut short or damaged.');
  final count = _le16(tail, end + 10), size = _le32(tail, end + 12), start = _le32(tail, end + 16);
  if (size > 64 << 20 || start + size > length) throw Refused('The zip file is damaged or too large to check.');
  final dir = readAt(f, start, size);
  final out = <ZipEntry>[];
  var at = 0, total = 0;
  for (var i = 0; i < count; i++) {
    if (at + 46 > dir.length || _le32(dir, at) != 0x02014b50) throw Refused('The zip file is damaged.');
    final n = _le16(dir, at + 28), extra = _le16(dir, at + 30), comment = _le16(dir, at + 32);
    if (at + 46 + n > dir.length) throw Refused('The zip file is damaged.');
    final e = ZipEntry(utf8.decode(dir.sublist(at + 46, at + 46 + n), allowMalformed: true), _le16(dir, at + 10),
        _le32(dir, at + 20), _le32(dir, at + 24), _le32(dir, at + 42));
    safePath(e.name);
    out.add(e);
    total += e.size;
    at += 46 + n + extra + comment;
  }
  if (out.length > limits.maxFiles) throw Refused('It has too many files.');
  limits.check(total, length);
  return (out, start);
}

Uint8List readZipEntry(RandomAccessFile f, ZipEntry e, [int cap = 4 << 20]) {
  if (e.size > cap || e.packed > cap) throw Refused('${clean(e.name, 80)} is far larger than it should be.');
  final h = readAt(f, e.offset, 30);
  if (_le32(h, 0) != 0x04034b50) throw Refused('The zip file is damaged.');
  final data = readAt(f, e.offset + 30 + _le16(h, 26) + _le16(h, 28), e.packed);
  if (e.method == 0) return data;
  if (e.method != 8) throw Refused('The zip file uses a compression Smelter does not read.');
  // Capped while inflating: the sizes in the directory may lie.
  final out = BytesBuilder();
  final filter = RawZLibFilter.inflateFilter(raw: true);
  try {
    filter.process(data, 0, data.length);
    for (var chunk = filter.processed(end: true); chunk != null; chunk = filter.processed(end: true)) {
      out.add(chunk);
      if (out.length > cap) throw Refused('${clean(e.name, 80)} unpacks to far more than it says.');
    }
  } on FormatException {
    throw Refused('The zip file is damaged.');
  } on FileSystemException {
    throw Refused('The zip file is damaged.');
  }
  return out.takeBytes();
}

/// package, versionName and versionCode from a compiled AndroidManifest.xml.
/// Strings are decoded only when an attribute uses one, and capped.
Map<String, String> readAndroidManifest(Uint8List b) {
  Never broken() => throw Refused('The Android manifest is damaged.');
  if (b.length < 8 || _le16(b, 0) != 0x0003) broken();
  var pool = -1, poolSize = 0;
  final out = <String, String>{};
  String string(int i) {
    if (pool < 0 || i >= _le32(b, pool + 8) || i >= 100000 || 28 + i * 4 + 4 > poolSize) return '';
    final utf8Pool = _le32(b, pool + 16) & 0x100 != 0;
    var p = pool + _le32(b, pool + 20) + _le32(b, pool + 28 + i * 4);
    final end = pool + poolSize;
    if (p + 2 > end) return '';
    if (utf8Pool) {
      p += b[p] & 0x80 != 0 ? 2 : 1;
      var n = b[p];
      if (n & 0x80 != 0) n = ((n & 0x7f) << 8) | b[++p];
      p++;
      return n > 1024 || p + n > end ? '' : utf8.decode(b.sublist(p, p + n), allowMalformed: true);
    }
    final n = _le16(b, p);
    p += 2;
    return n > 1024 || p + n * 2 > end ? '' : String.fromCharCodes([for (var j = 0; j < n; j++) _le16(b, p + j * 2)]);
  }

  var at = 8;
  for (var chunk = 0; chunk < 10000 && at + 8 <= b.length; chunk++) {
    final type = _le16(b, at), size = _le32(b, at + 4);
    if (size < 8 || at + size > b.length) break;
    if (type == 0x0001 && size >= 28 && pool < 0) (pool, poolSize) = (at, size);
    if (type == 0x0102 && size >= 36) {
      // The first element is <manifest>.
      final attrs = min(_le16(b, at + 28), 256);
      var a = at + 16 + _le16(b, at + 24);
      for (var i = 0; i < attrs && a + 20 <= at + size; i++, a += 20) {
        final name = string(_le32(b, a + 4));
        if (name != 'package' && name != 'versionName' && name != 'versionCode') continue;
        final raw = _le32(b, a + 8);
        out[name] = raw == 0xffffffff ? '${_le32(b, a + 16)}' : string(raw);
      }
      break;
    }
    at += size;
  }
  return out;
}

// --- ELF ---------------------------------------------------------------------

class Elf {
  Elf(this.is64, this.sectionEnd, this.needed);
  final bool is64;

  /// Where the section table ends: an AppImage's filesystem starts there.
  final int sectionEnd;

  /// Shared libraries it asks for.
  final List<String> needed;

  /// Reads the ELF at [base] in [f]; null when it isn't a little-endian ELF.
  static Elf? read(RandomAccessFile f, int base, int size) {
    if (size < 64) return null;
    final h = readAt(f, base, 64);
    if (!hasMagic(h, [0x7f, 0x45, 0x4c, 0x46]) || h[5] != 1 || (h[4] != 1 && h[4] != 2)) return null;
    final is64 = h[4] == 2;
    final d = ByteData.sublistView(h);
    int word(ByteData b, int o) => is64 ? b.getUint64(o, Endian.little) : b.getUint32(o, Endian.little);
    final phoff = word(d, is64 ? 32 : 28), shoff = word(d, is64 ? 40 : 32);
    final phsize = d.getUint16(is64 ? 54 : 42, Endian.little), phnum = d.getUint16(is64 ? 56 : 44, Endian.little);
    final shsize = d.getUint16(is64 ? 58 : 46, Endian.little), shnum = d.getUint16(is64 ? 60 : 48, Endian.little);
    final needed = <String>[];
    if (phnum > 0 && phsize >= (is64 ? 56 : 32) && phnum < 256 && phoff >= 0 && phoff + phnum * phsize <= size) {
      final loads = <(int, int, int)>[]; // vaddr, offset, filesz
      var dynAt = 0, dynSize = 0;
      for (var i = 0; i < phnum; i++) {
        final p = ByteData.sublistView(readAt(f, base + phoff + i * phsize, phsize));
        final type = p.getUint32(0, Endian.little);
        final offset = word(p, is64 ? 8 : 4), vaddr = word(p, is64 ? 16 : 8), filesz = word(p, is64 ? 32 : 16);
        if (type == 1) loads.add((vaddr, offset, filesz));
        if (type == 2) (dynAt, dynSize) = (offset, filesz);
      }
      if (dynSize > 0 && dynSize < 1 << 20 && dynAt >= 0 && dynAt + dynSize <= size) {
        final dyn = ByteData.sublistView(readAt(f, base + dynAt, dynSize));
        final step = is64 ? 16 : 8, names = <int>[];
        var strtab = -1;
        for (var o = 0; o + step <= dynSize; o += step) {
          final tag = word(dyn, o), value = word(dyn, o + step ~/ 2);
          if (tag == 0) break;
          if (tag == 1) names.add(value);
          if (tag == 5) strtab = value;
        }
        for (final (vaddr, offset, filesz) in loads) {
          if (strtab < vaddr || strtab >= vaddr + filesz) continue;
          final table = offset + strtab - vaddr;
          for (final n in names.take(500)) {
            final at = table + n;
            if (at < 0 || at >= size) continue;
            needed.add(_text(readAt(f, base + at, min(256, size - at))));
          }
          break;
        }
      }
    }
    return Elf(is64, shoff + shsize * shnum, needed);
  }
}

// --- rpm header --------------------------------------------------------------

/// The [wanted] tags of one header section (a String, a list of Strings or a
/// list of ints; an empty list for tags only asked about), and where it ends.
(Map<int, Object>, int) readRpmHeader(RandomAccessFile f, int at, Set<int> wanted) {
  Never broken() => throw Refused('The package header is damaged.');
  final h = readAt(f, at, 16);
  if (!hasMagic(h, [0x8e, 0xad, 0xe8, 0x01])) broken();
  final count = _be32(h, 8), size = _be32(h, 12);
  if (count > 4096 || size > 32 << 20) broken();
  final index = readAt(f, at + 16, count * 16), store = readAt(f, at + 16 + count * 16, size);
  final out = <int, Object>{};
  // Many tags may point at the same bytes: what comes out is what is capped.
  var budget = 8 << 20;
  void spend(int n) {
    if ((budget -= n) < 0) throw Refused('The package header is absurdly large.');
  }

  for (var i = 0; i < count; i++) {
    final tag = _be32(index, i * 16), type = _be32(index, i * 16 + 4);
    var o = _be32(index, i * 16 + 8);
    final n = _be32(index, i * 16 + 12);
    if (!wanted.contains(tag)) continue;
    if (o >= size || n > 100000 || out.containsKey(tag)) broken();
    if (type == 6 || type == 8 || type == 9) {
      final strings = <String>[];
      for (var j = 0; j < n && o < size && (type != 6 || j == 0); j++) {
        var end = store.indexOf(0, o);
        if (end < 0) end = size;
        spend(end - o + 16);
        strings.add(utf8.decode(store.sublist(o, end), allowMalformed: true));
        o = end + 1;
      }
      out[tag] = type == 6 ? (strings.isEmpty ? '' : strings.first) : strings;
    } else if (type == 3 && o + n * 2 <= size) {
      spend(n * 8);
      out[tag] = [for (var j = 0; j < n; j++) ByteData.sublistView(store).getUint16(o + j * 2)];
    } else {
      out[tag] = const <int>[];
    }
  }
  return (out, at + 16 + count * 16 + size);
}

// --- cpio (.rpm payload) -----------------------------------------------------

/// "New ascii" cpio only: no other format is guessed at.
List<Entry> readCpio(File file, Limits limits) {
  final f = file.openSync();
  try {
    final length = f.lengthSync();
    final out = <Entry>[];
    final linked = <String, int>{}; // inode to the entry holding its contents
    final waiting = <(int, String)>[];
    var at = 0, total = 0;
    final clock = Stopwatch()..start();
    Never broken() => throw Refused('The package contents are damaged, or not a cpio archive.');
    while (true) {
      if (at + 6 > length) broken();
      final magic = String.fromCharCodes(readAt(f, at, 6));
      if (magic != '070701' && magic != '070702') broken();
      final h = readAt(f, at, 110);
      int field(int i) => int.tryParse(String.fromCharCodes(h, 6 + i * 8, 14 + i * 8), radix: 16) ?? broken();
      final inode = '${field(0)}:${field(7)}:${field(8)}';
      final mode = field(1), links = field(4), size = field(6), nameSize = field(11);
      if (nameSize < 1 || nameSize > maxPath + 1 || size < 0) broken();
      final name = _text(readAt(f, at + 110, nameSize));
      final data = (at + 110 + nameSize + 3) ~/ 4 * 4;
      if (name == 'TRAILER!!!') break;
      if (data + size > length) broken();
      var kind = switch (mode & 0xf000) { 0x8000 => Kind.file, 0x4000 => Kind.dir, 0xa000 => Kind.symlink, _ => Kind.device };
      var link = '';
      if (kind == Kind.dir && size != 0) broken();
      if (kind == Kind.symlink) {
        if (size > maxPath) broken();
        link = _text(readAt(f, data, size));
      }
      if (kind == Kind.file && links > 1) {
        if (size == 0) {
          waiting.add((out.length, inode));
        } else {
          linked[inode] = out.length;
        }
      }
      total += kind == Kind.file ? size : 0;
      if (total > limits.maxTotal) throw Refused('It unpacks to more than ${sizeText(limits.maxTotal)}.');
      out.add(Entry(name, kind, size: kind == Kind.file ? size : 0, mode: mode & 0xfff, link: link, offset: data));
      if (out.length > limits.maxFiles) throw Refused('It has more than ${limits.maxFiles} files.');
      if (clock.elapsed > limits.time) throw Refused('Reading it took too long.');
      at = (data + size + 3) ~/ 4 * 4;
    }
    // Hard links carry their contents once.
    for (final (i, inode) in waiting) {
      final holder = linked[inode];
      if (holder == null) continue;
      final e = out[i];
      out[i] = Entry(e.path, Kind.hardlink, mode: e.mode, link: out[holder].path);
    }
    return out;
  } finally {
    f.closeSync();
  }
}

// --- flatpak bundle ----------------------------------------------------------

/// The strings [wanted] from a single-file bundle's metadata, read from the
/// GVariant itself: an OSTree static delta, a tuple whose first member is that
/// a{sv}. Each may be there once at most.
Map<String, String> bundleStrings(RandomAccessFile f, Set<String> wanted) {
  Never broken() => throw Refused('The bundle is damaged.');
  int width(int n) => n <= 0xff ? 1 : (n <= 0xffff ? 2 : (n <= 0xffffffff ? 4 : 8));
  int number(Uint8List b) => b.reversed.fold(0, (v, x) => v << 8 | x);
  final length = f.lengthSync(), outer = width(length);
  if (length < 16) broken();
  final end = number(readAt(f, length - outer, outer));
  if (end < 4 || end > length - outer || end > 4 << 20) broken();
  final meta = readAt(f, 0, end), k = width(end);
  if (end < k) broken();
  final table = number(Uint8List.sublistView(meta, end - k));
  if (table > end - k || (end - table) % k != 0) broken();
  final count = (end - table) ~/ k;
  if (count > 4096) broken();
  final out = <String, String>{};
  var start = 0;
  for (var i = 0; i < count; i++) {
    final stop = number(Uint8List.sublistView(meta, table + i * k, table + (i + 1) * k));
    start = (start + 7) ~/ 8 * 8;
    if (stop <= start || stop > table) broken();
    final entry = Uint8List.sublistView(meta, start, stop), w = width(entry.length);
    start = stop;
    final keyEnd = number(Uint8List.sublistView(entry, entry.length - w));
    if (keyEnd < 1 || keyEnd > entry.length - w || entry[keyEnd - 1] != 0) broken();
    final key = utf8.decode(entry.sublist(0, keyEnd - 1), allowMalformed: true);
    if (!wanted.contains(key)) continue;
    final from = (keyEnd + 7) ~/ 8 * 8, to = entry.length - w;
    // The variant: the string, its NUL, a NUL, then the type "s".
    if (to - from < 3 || entry[to - 1] != 0x73 || entry[to - 2] != 0 || entry[to - 3] != 0) broken();
    if (out.containsKey(key)) broken();
    out[key] = utf8.decode(entry.sublist(from, to - 3), allowMalformed: true);
  }
  return out;
}
