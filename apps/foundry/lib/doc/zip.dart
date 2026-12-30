// An Office file taken apart and put together again. What is not changed is
// copied as it was, still packed, so nothing in it can change on the way.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class _Entry {
  _Entry(this.method, this.crc, this.size, this.packed);
  final int method, crc, size;
  final Uint8List packed;
}

class Zip {
  final _entries = <String, _Entry>{};
  bool changed = false;

  Iterable<String> get names => _entries.keys;
  bool has(String name) => _entries.containsKey(name);

  /// Null if it is not a zip (a locked Office file is not).
  static Zip? read(Uint8List bytes) {
    try {
      final data = ByteData.sublistView(bytes);
      var end = bytes.length - 22;
      while (end >= 0 && data.getUint32(end, Endian.little) != 0x06054b50) {
        end--;
      }
      if (end < 0) return null;
      var at = data.getUint32(end + 16, Endian.little);
      final count = data.getUint16(end + 10, Endian.little);
      // Past what this reads (zip64): left alone.
      if (at == 0xffffffff || count == 0xffff) return null;
      final zip = Zip();
      for (var i = 0; i < count; i++) {
        if (data.getUint32(at, Endian.little) != 0x02014b50) return null;
        final method = data.getUint16(at + 10, Endian.little);
        final crc = data.getUint32(at + 16, Endian.little);
        final packed = data.getUint32(at + 20, Endian.little);
        final size = data.getUint32(at + 24, Endian.little);
        final nameLength = data.getUint16(at + 28, Endian.little);
        final skip = data.getUint16(at + 30, Endian.little) + data.getUint16(at + 32, Endian.little);
        final local = data.getUint32(at + 42, Endian.little);
        final name = utf8.decode(bytes.sublist(at + 46, at + 46 + nameLength), allowMalformed: true);
        final start = local + 30 + data.getUint16(local + 26, Endian.little) + data.getUint16(local + 28, Endian.little);
        zip._entries[name] = _Entry(method, crc, size, Uint8List.sublistView(bytes, start, start + packed));
        at += 46 + nameLength + skip;
      }
      return zip;
    } catch (_) {
      return null;
    }
  }

  String? text(String name) {
    final e = _entries[name];
    // Nothing that is read as words is this large.
    if (e == null || e.size > 256 << 20) return null;
    final raw = e.method == 0 ? e.packed : ZLibDecoder(raw: true).convert(e.packed);
    return utf8.decode(raw, allowMalformed: true);
  }

  /// A part's bytes as they are.
  Uint8List? data(String name) {
    final e = _entries[name];
    if (e == null || e.size > 256 << 20) return null;
    return e.method == 0 ? e.packed : Uint8List.fromList(ZLibDecoder(raw: true).convert(e.packed));
  }

  void put(String name, List<int> raw) {
    final packed = Uint8List.fromList(ZLibEncoder(raw: true).convert(raw));
    _entries[name] = _Entry(8, _crc(raw), raw.length, packed);
    changed = true;
  }

  void write(String name, String content) {
    if (text(name) == content) return;
    put(name, utf8.encode(content));
  }

  void remove(String name) {
    if (_entries.remove(name) != null) changed = true;
  }

  Uint8List bytes() {
    final out = BytesBuilder(copy: false), list = BytesBuilder();
    Uint8List le(List<(int, int)> fields) {
      final b = ByteData(fields.fold(0, (n, f) => n + f.$2));
      var at = 0;
      for (final (v, n) in fields) {
        n == 2 ? b.setUint16(at, v, Endian.little) : b.setUint32(at, v, Endian.little);
        at += n;
      }
      return b.buffer.asUint8List();
    }

    for (final MapEntry(key: name, value: e) in _entries.entries) {
      final n = utf8.encode(name), at = out.length;
      // Version 20, names in UTF-8, one fixed date.
      final common = le([(20, 2), (0x0800, 2), (e.method, 2), (0, 2), (0x21, 2), (e.crc, 4), (e.packed.length, 4), (e.size, 4), (n.length, 2), (0, 2)]);
      out
        ..add(le([(0x04034b50, 4)]))
        ..add(common)
        ..add(n)
        ..add(e.packed);
      list
        ..add(le([(0x02014b50, 4), (20, 2)]))
        ..add(common)
        ..add(le([(0, 2), (0, 2), (0, 2), (0, 4), (at, 4)]))
        ..add(n);
    }
    final at = out.length, size = list.length;
    out
      ..add(list.takeBytes())
      ..add(le([(0x06054b50, 4), (0, 2), (0, 2), (_entries.length, 2), (_entries.length, 2), (size, 4), (at, 4), (0, 2)]));
    return out.takeBytes();
  }

  static final _table = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });

  static int _crc(List<int> data) {
    var c = 0xffffffff;
    for (final b in data) {
      c = _table[(c ^ b) & 0xff] ^ (c >> 8);
    }
    return c ^ 0xffffffff;
  }

  /// The slides' parts in the order they are shown.
  List<String> slides() {
    final rels = text('ppt/_rels/presentation.xml.rels') ?? '';
    String? attribute(String tag, String name) => RegExp('\\s$name="([^"]*)"').firstMatch(tag)?[1];
    final targets = {
      for (final m in RegExp(r'<Relationship [^>]*>').allMatches(rels)) attribute(m[0]!, 'Id'): attribute(m[0]!, 'Target')?.replaceFirst('/ppt/', ''),
    };
    return [
      for (final m in RegExp(r'<p:sldId [^>]*>').allMatches(text('ppt/presentation.xml') ?? '')) 'ppt/${targets[attribute(m[0]!, 'r:id')]}',
    ];
  }
}
