import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/net_speed.dart';

void main() {
  test('parseNetDev skips loopback and sums active interfaces', () {
    const sample = '''
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo:   10000      10    0    0    0     0          0         0    10000      10    0    0    0     0       0          0
 wlan0:   50000      20    0    0    0     0          0         0    12000      15    0    0    0     0       0          0
  eth0:   25000      10    0    0    0     0          0         0     3000       5    0    0    0     0       0          0
   bad: 1 2 3
''';
    final c = parseNetDev(sample);
    expect(c, isNotNull);
    expect(c!.rxBytes, 75000);
    expect(c.txBytes, 15000);
  });

  test('parseNetDev returns null when no non-loopback interfaces exist', () {
    const onlyLo = '''
Inter-|   Receive | Transmit
    lo:       0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
''';
    expect(parseNetDev(onlyLo), isNull);
    expect(parseNetDev(''), isNull);
  });

  test('computeRate calculates throughput and handles resets', () {
    final r = computeRate(
      const NetCounters(1000, 500),
      const NetCounters(5000, 1500),
      const Duration(seconds: 2),
    );
    expect(r.down, 2000);
    expect(r.up, 500);

    final reset = computeRate(
      const NetCounters(5000, 5000),
      const NetCounters(100, 200),
      const Duration(seconds: 2),
    );
    expect(reset.down, 0);
    expect(reset.up, 0);

    final zero = computeRate(
      const NetCounters(1000, 1000),
      const NetCounters(5000, 5000),
      Duration.zero,
    );
    expect(zero.down, 0);
    expect(zero.up, 0);
  });

  test('formatRate produces compact readable units', () {
    expect(formatRate(0), '0K/s');
    expect(formatRate(512), '0K/s');
    expect(formatRate(double.nan), '0K/s');
    expect(formatRate(12 * 1024), '12K/s');
    expect(formatRate(999 * 1024), '999K/s');
    expect(formatRate(1.4 * 1024 * 1024), '1.4M/s');
    expect(formatRate(128 * 1024 * 1024), '128M/s');
    expect(formatRate(1.5 * 1024 * 1024 * 1024), '1.5G/s');
  });
}
