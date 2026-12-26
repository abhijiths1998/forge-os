// What a widget asks of whoever draws it: live data, the palette and a few
// actions. The shell gives it the real desktop; the Widgets app gives it what
// it can and sample data for previews. Kinds see only this, never a shell.

import 'package:flutter/foundation.dart';
import 'package:forge_ui/forge_ui.dart';

import 'store.dart';

/// Where a widget is drawn: on the desktop or in the board's column.
enum WidgetPlace { desktop, board }

class SystemSample {
  const SystemSample({
    required this.cpuPercent,
    required this.cpuMhz,
    required this.memUsedMb,
    required this.memTotalMb,
    required this.uptimeSecs,
    required this.load1,
    this.gpuPercent,
    this.gpuMemUsedMb,
    this.gpuPowerW,
  });
  final double cpuPercent, load1;
  final int cpuMhz, memUsedMb, memTotalMb, uptimeSecs;
  final int? gpuPercent, gpuMemUsedMb;
  final double? gpuPowerW;
}

class ThermalSample {
  const ThermalSample({this.cpuTemp, this.gpuTemp, this.fansRpm = const [], this.heldByGame = false, this.available = false, this.profiles = const [], this.profile = ''});
  final double? cpuTemp, gpuTemp;
  final List<int> fansRpm;
  final bool heldByGame, available;
  final List<String> profiles;
  final String profile;
}

class BatterySample {
  const BatterySample({this.available = false, this.charging = false, this.plugged = false, this.percent = 0, this.minutesLeft});
  final bool available, charging, plugged;
  final int percent;
  final int? minutesLeft;
}

class PowerSample {
  const PowerSample({this.available = false, this.profiles = const [], this.active = ''});
  final bool available;
  final List<String> profiles;
  final String active;
}

/// The last few minutes of each reading, newest last.
class HistorySample {
  const HistorySample({this.cpu = const [], this.mem = const [], this.gpu = const [], this.cpuTemp = const [], this.capacity = 120});
  final List<double> cpu, mem, gpu, cpuTemp;
  final int capacity;
}

abstract class WidgetData {
  /// Set once at startup, before any widget is built.
  static late WidgetData instance;

  ForgePalette get palette;

  /// The panel's choice of hours, for widgets set to follow it.
  bool get clock24H;

  /// Null until the first reading arrives.
  SystemSample? get system;
  ThermalSample? get thermal;
  BatterySample? get battery;
  PowerSample? get power;
  HistorySample get history;

  /// Notifies when there is a new reading worth drawing in [place].
  Listenable readings(WidgetPlace place);

  /// Nothing in [place] can be seen (covered, locked): timers skip drawing.
  bool covered(WidgetPlace place);

  void setThermalProfile(String profile);
  void setPowerProfile(String profile);

  /// Opens a configured role ("thermal") or an app by its desktop id.
  void openRole(String role);
  void openApp(String id);

  void notify(String title, String body, {String app = 'Forge Widgets', String icon = 'org.forgeos.widgets'});

  /// Shows the widget's options sheet.
  void openOptions(WidgetSpec spec);

  /// A text field in [place] is under the pointer or being typed in (or no
  /// longer): a desktop surface takes the keyboard only for that long.
  void wantKeyboard(Object field, bool wanted) {}

  /// Notifies when the keyboard went elsewhere: fields drop their focus.
  Listenable get keyboardLost;
}
