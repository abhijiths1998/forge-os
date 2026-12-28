// Reads aggregate network throughput (receive/transmit bytes per second) from
// /proc/net/dev without needing daemon/IPC changes.

import 'dart:io';

import 'package:flutter/foundation.dart';

/// Cumulative receive/transmit byte counters across non-loopback interfaces.
class NetCounters {
  const NetCounters(this.rxBytes, this.txBytes);
  final int rxBytes;
  final int txBytes;
}

/// Instantaneous download/upload speed in bytes per second.
class NetRate {
  const NetRate(this.down, this.up);
  final double down;
  final double up;
}

/// Parses Linux `/proc/net/dev` and sums rx/tx bytes across all non-loopback
/// interfaces. Returns null if the file has no valid interface rows.
NetCounters? parseNetDev(String raw) {
  var rx = 0;
  var tx = 0;
  var found = false;
  for (final line in raw.split('\n')) {
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    final name = line.substring(0, colon).trim();
    if (name.isEmpty || name == 'lo') continue;
    final cols = line.substring(colon + 1).trim().split(RegExp(r'\s+'));
    if (cols.length < 9) continue;
    final r = int.tryParse(cols[0]);
    final t = int.tryParse(cols[8]);
    if (r == null || t == null) continue;
    rx += r;
    tx += t;
    found = true;
  }
  return found ? NetCounters(rx, tx) : null;
}

/// Computes bytes/sec between two snapshots, returning 0 on counter reset or
/// non-positive elapsed time.
NetRate computeRate(NetCounters prev, NetCounters curr, Duration elapsed) {
  final secs = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
  if (secs <= 0) return const NetRate(0, 0);
  final dRx = curr.rxBytes >= prev.rxBytes ? curr.rxBytes - prev.rxBytes : 0;
  final dTx = curr.txBytes >= prev.txBytes ? curr.txBytes - prev.txBytes : 0;
  return NetRate(dRx / secs, dTx / secs);
}

/// Compact tabular throughput string (e.g. `0K/s`, `42K/s`, `1.4M/s`, `128M/s`).
String formatRate(double bytesPerSec) {
  if (bytesPerSec.isNaN || bytesPerSec.isInfinite || bytesPerSec < 1024) {
    return '0K/s';
  }
  final kb = bytesPerSec / 1024;
  if (kb < 1000) return '${kb.round()}K/s';
  final mb = kb / 1024;
  if (mb < 100) return '${mb.toStringAsFixed(1)}M/s';
  if (mb < 1000) return '${mb.round()}M/s';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(1)}G/s';
}

/// Under this many bytes a second the panel reads 0K/s: a connected machine
/// is never quite silent, and each new figure is a frame.
const panelRateFloor = 16 * 1024;

/// [formatRate] as the panel shows it.
String panelRate(double bytesPerSec) => formatRate(bytesPerSec < panelRateFloor ? 0 : bytesPerSec);

/// Live sampler fed on daemon ticks so the panel draws 0 extra frames when idle.
class NetSpeed {
  NetSpeed._();
  static final NetSpeed instance = NetSpeed._();

  NetCounters? _prev;
  DateTime? _prevAt;
  NetRate? _rate;
  String _shownKey = '';

  /// Latest measured rate, or null if `/proc/net/dev` is unavailable or only
  /// one sample has been taken so far.
  NetRate? get rate => _rate;

  @visibleForTesting
  set rate(NetRate? r) => _rate = r;

  /// Compact key for repaint gating.
  String get displayKey => _rate == null ? '' : '${panelRate(_rate!.down)}|${panelRate(_rate!.up)}';

  /// True if the displayed speed text differs from the last painted one.
  bool get changedSincePaint => displayKey != _shownKey;

  /// Records the current displayed speed as painted.
  void markPainted() {
    _shownKey = displayKey;
  }

  /// Over less than this, the bytes are a burst and not a speed.
  static const minWindow = Duration(seconds: 1);

  /// Reads `/proc/net/dev` and updates [rate]. Errors leave [rate] as null.
  /// Daemon events come at any time: one close on the last keeps its figure.
  void sample({DateTime? at}) {
    final now = at ?? DateTime.now();
    if (_prevAt != null && now.difference(_prevAt!) < minWindow) return;
    try {
      final raw = File('/proc/net/dev').readAsStringSync();
      final curr = parseNetDev(raw);
      if (curr == null) {
        _rate = null;
        return;
      }
      if (_prev != null && _prevAt != null) {
        _rate = computeRate(_prev!, curr, now.difference(_prevAt!));
      } else {
        _rate = const NetRate(0, 0);
      }
      _prev = curr;
      _prevAt = now;
    } catch (_) {
      _rate = null;
    }
  }
}
