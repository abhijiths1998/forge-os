// Time zones, from the system's own /usr/share/zoneinfo (Dart only knows the
// local one): TZif files (RFC 8536) and the rule in their last line.

import 'dart:io';
import 'dart:typed_data';

const zoneRoot = '/usr/share/zoneinfo';

/// "M3.5.0/1": when summer time starts or ends.
class _Rule {
  _Rule(this.kind, this.a, this.b, this.c, this.seconds);
  final String kind;
  final int a, b, c, seconds;

  /// That day in [year], at the rule's local time, as if it were UTC.
  DateTime on(int year) {
    DateTime day;
    if (kind == 'M') {
      // Month a, week b (5: the last), weekday c (0: Sunday).
      final first = DateTime.utc(year, a, 1);
      var d = 1 + (c - first.weekday % 7 + 7) % 7 + (b - 1) * 7;
      final length = DateTime.utc(year, a + 1, 0).day;
      while (d > length) {
        d -= 7;
      }
      day = DateTime.utc(year, a, d);
    } else if (kind == 'J') {
      // Day 1–365, February 29 never counted.
      final leap = DateTime.utc(year, 3, 0).day == 29;
      day = DateTime.utc(year, 1, a + (leap && a >= 60 ? 1 : 0));
    } else {
      day = DateTime.utc(year, 1, 1 + a);
    }
    return day.add(Duration(seconds: seconds));
  }
}

/// A POSIX TZ string: "CET-1CEST,M3.5.0,M10.5.0/3".
class PosixRule {
  PosixRule._(this.standard, this.summer, this._start, this._end);
  final Duration standard;
  final Duration? summer;
  final _Rule? _start, _end;

  static PosixRule? parse(String s) {
    var i = 0;
    String? take(Pattern p) {
      final m = p.matchAsPrefix(s, i);
      if (m == null) return null;
      i = m.end;
      return m[0];
    }

    final name = RegExp(r'<[^>]*>|[A-Za-z]{3,}');
    int? time() {
      final m = RegExp(r'([+-]?)(\d{1,3})(?::(\d\d))?(?::(\d\d))?').matchAsPrefix(s, i);
      if (m == null) return null;
      i = m.end;
      final v = int.parse(m[2]!) * 3600 + int.parse(m[3] ?? '0') * 60 + int.parse(m[4] ?? '0');
      return m[1] == '-' ? -v : v;
    }

    _Rule? rule() {
      if (take(',') == null) return null;
      final m = RegExp(r'M(\d+)\.(\d)\.(\d)|J(\d+)|(\d+)').matchAsPrefix(s, i);
      if (m == null) return null;
      i = m.end;
      var at = 7200;
      if (take('/') != null) at = time() ?? 7200;
      if (m[1] != null) return _Rule('M', int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), at);
      if (m[4] != null) return _Rule('J', int.parse(m[4]!), 0, 0, at);
      return _Rule('n', int.parse(m[5]!), 0, 0, at);
    }

    if (take(name) == null) return null;
    final std = time();
    if (std == null) return null;
    // POSIX counts west of Greenwich as positive.
    final standard = Duration(seconds: -std);
    if (take(name) == null) return PosixRule._(standard, null, null, null);
    final given = time();
    final summer = given == null ? standard + const Duration(hours: 1) : Duration(seconds: -given);
    final start = rule(), end = rule();
    if (start == null || end == null) return PosixRule._(standard, null, null, null);
    return PosixRule._(standard, summer, start, end);
  }

  Duration offsetAt(DateTime utc) {
    final dst = summer;
    if (dst == null) return standard;
    final year = utc.add(standard).year;
    final start = _start!.on(year).subtract(standard), end = _end!.on(year).subtract(dst);
    final on = start.isBefore(end)
        ? !utc.isBefore(start) && utc.isBefore(end)
        // South of the equator summer spans the new year.
        : !utc.isBefore(start) || utc.isBefore(end);
    return on ? dst : standard;
  }
}

class Zone {
  Zone._(this.name, this._times, this._offsets, this._first, this._rule);
  final String name;
  final List<int> _times;
  final List<Duration> _offsets;
  final Duration _first;
  final PosixRule? _rule;

  static final _cache = <String, Zone?>{};

  static Zone? load(String name, {String root = zoneRoot}) => _cache.putIfAbsent('$root/$name', () {
        if (name.contains('..') || name.startsWith('/')) return null;
        try {
          return parse(name, File('$root/$name').readAsBytesSync());
        } catch (_) {
          return null;
        }
      });

  static Zone? parse(String name, Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    var at = 0;
    List<int> header() {
      if (String.fromCharCodes(bytes, at, at + 4) != 'TZif') throw const FormatException('not TZif');
      final counts = [for (var i = 0; i < 6; i++) data.getUint32(at + 20 + i * 4)];
      at += 44;
      return counts;
    }

    final version = bytes[4];
    var [isut, isstd, leap, times, types, chars] = header();
    var width = 4;
    // Version 2 on: the data again, with 64-bit times.
    if (version >= 0x32) {
      at += times * 5 + types * 6 + chars + leap * 8 + isstd + isut;
      [isut, isstd, leap, times, types, chars] = header();
      width = 8;
    }
    final when = [for (var i = 0; i < times; i++) width == 8 ? data.getInt64(at + i * 8) : data.getInt32(at + i * 4)];
    at += times * width;
    final which = bytes.sublist(at, at + times);
    at += times;
    final kinds = [for (var i = 0; i < types; i++) (Duration(seconds: data.getInt32(at + i * 6)), bytes[at + i * 6 + 4] != 0)];
    at += types * 6 + chars + leap * (width + 4) + isstd + isut;
    PosixRule? rule;
    if (width == 8 && at < bytes.length) rule = PosixRule.parse(String.fromCharCodes(bytes, at + 1).split('\n').first);
    final first = kinds.where((k) => !k.$2).firstOrNull ?? kinds.first;
    return Zone._(name, when, [for (final i in which) kinds[i].$1], first.$1, rule);
  }

  Duration offsetAt(DateTime time) {
    final utc = time.toUtc();
    final s = utc.millisecondsSinceEpoch ~/ 1000;
    if (_times.isEmpty || s >= _times.last) return _rule?.offsetAt(utc) ?? (_offsets.isEmpty ? _first : _offsets.last);
    if (s < _times.first) return _first;
    var lo = 0, hi = _times.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      _times[mid] <= s ? lo = mid : hi = mid - 1;
    }
    return _offsets[lo];
  }

  /// The wall clock there, as the fields of a UTC DateTime.
  DateTime at(DateTime time) => time.toUtc().add(offsetAt(time));
}

/// Cities people type that aren't a zone's own name.
const _aliases = {
  'mumbai': 'Asia/Kolkata', 'delhi': 'Asia/Kolkata', 'new delhi': 'Asia/Kolkata', 'bangalore': 'Asia/Kolkata', 'bengaluru': 'Asia/Kolkata',
  'chennai': 'Asia/Kolkata', 'hyderabad': 'Asia/Kolkata', 'calcutta': 'Asia/Kolkata', 'beijing': 'Asia/Shanghai', 'shenzhen': 'Asia/Shanghai',
  'san francisco': 'America/Los_Angeles', 'seattle': 'America/Los_Angeles', 'boston': 'America/New_York', 'washington': 'America/New_York',
  'miami': 'America/New_York', 'montreal': 'America/Toronto', 'dallas': 'America/Chicago', 'houston': 'America/Chicago',
  'munich': 'Europe/Berlin', 'frankfurt': 'Europe/Berlin', 'geneva': 'Europe/Zurich', 'barcelona': 'Europe/Madrid', 'milan': 'Europe/Rome',
  'abu dhabi': 'Asia/Dubai', 'utc': 'UTC', 'gmt': 'UTC',
};

List<String>? _zones;

List<String> _names(String root) {
  try {
    return [
      for (final line in File('$root/zone1970.tab').readAsLinesSync())
        if (!line.startsWith('#') && line.split('\t').length > 2) line.split('\t')[2],
    ];
  } catch (_) {
    return const [];
  }
}

/// "Tokyo", "new york", "Europe/London" → the zone's name; null if unknown.
String? findZone(String query, {String root = zoneRoot}) {
  final q = query.trim().toLowerCase().replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ');
  if (q.isEmpty) return null;
  if (_aliases[q] case final a?) return a;
  final zones = root == zoneRoot ? (_zones ??= _names(root)) : _names(root);
  String city(String z) => z.split('/').last.toLowerCase().replaceAll('_', ' ');
  return zones.where((z) => z.toLowerCase().replaceAll('_', ' ') == q).firstOrNull ??
      zones.where((z) => city(z) == q).firstOrNull ??
      (q.length >= 4 ? zones.where((z) => city(z).startsWith(q)).firstOrNull : null);
}
