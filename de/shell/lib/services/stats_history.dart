// The last few minutes of hearth-daemon's stats, for the widgets' graphs.
// Fed on every daemon tick (even the ones the panel skips repainting for);
// only what listens to `tick` repaints.

import 'package:flutter/foundation.dart';
import 'package:forge_bridge/forge_bridge.dart';

class StatsHistory {
  StatsHistory._();
  static final StatsHistory instance = StatsHistory._();

  /// Samples kept per series (about 4 minutes at the daemon's 2 s tick).
  static const length = 120;

  final cpu = <double>[];
  final mem = <double>[];
  final gpu = <double>[];
  final cpuTemp = <double>[];
  final gpuTemp = <double>[];

  /// Bumped after each sample.
  final tick = ValueNotifier<int>(0);

  void add(DaemonState s) {
    final st = s.system;
    void push(List<double> l, double? v) {
      if (v == null) return;
      l.add(v);
      if (l.length > length) l.removeAt(0);
    }

    push(cpu, st.cpuPercent);
    push(mem, st.memTotalMb > 0 ? st.memUsedMb * 100 / st.memTotalMb : null);
    push(gpu, st.gpuPercent?.toDouble());
    push(cpuTemp, s.thermal.cpuTemp);
    push(gpuTemp, s.thermal.gpuTemp);
    tick.value++;
  }
}
