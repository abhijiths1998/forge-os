// The widgets' live data and actions, from the real desktop.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import '../services/shell_state.dart';
import '../services/stats_history.dart';
import 'gate.dart';

class ShellWidgetData extends WidgetData {
  ShellState get _s => ShellState.instance;

  @override
  ForgePalette get palette => _s.palette;
  @override
  bool get clock24H => _s.config?.panel.clock24H ?? false;

  @override
  SystemSample? get system {
    final s = _s.system?.system;
    if (s == null) return null;
    return SystemSample(
      cpuPercent: s.cpuPercent,
      cpuMhz: s.cpuMhz,
      memUsedMb: s.memUsedMb,
      memTotalMb: s.memTotalMb,
      uptimeSecs: s.uptimeSecs,
      load1: s.load1,
      gpuPercent: s.gpuPercent,
      gpuMemUsedMb: s.gpuMemUsedMb,
      gpuPowerW: s.gpuPowerW,
    );
  }

  @override
  ThermalSample? get thermal {
    final t = _s.system?.thermal;
    if (t == null) return null;
    return ThermalSample(cpuTemp: t.cpuTemp, gpuTemp: t.gpuTemp, fansRpm: t.fansRpm.toList(), heldByGame: t.heldByGame, available: t.available, profiles: t.profiles, profile: t.profile);
  }

  @override
  BatterySample? get battery {
    final b = _s.system?.battery;
    if (b == null) return null;
    return BatterySample(available: b.available, charging: b.charging, plugged: b.plugged, percent: b.percent, minutesLeft: b.minutesLeft);
  }

  @override
  PowerSample? get power {
    final p = _s.system?.power;
    return p == null ? null : PowerSample(available: p.available, profiles: p.profiles, active: p.active);
  }

  @override
  HistorySample get history {
    final h = StatsHistory.instance;
    return HistorySample(cpu: h.cpu, mem: h.mem, gpu: h.gpu, cpuTemp: h.cpuTemp, capacity: StatsHistory.length);
  }

  @override
  Listenable readings(WidgetPlace place) => place == WidgetPlace.desktop ? DesktopGate.instance.stats : StatsHistory.instance.tick;
  @override
  bool covered(WidgetPlace place) => DesktopGate.skip(place == WidgetPlace.desktop);

  @override
  void setThermalProfile(String profile) => _s.daemon(Request.setThermalProfile(profile: profile));
  @override
  void setPowerProfile(String profile) => _s.daemon(Request.setPowerProfile(profile: profile));

  @override
  void openRole(String role) => _s.runRole(role);

  @override
  void openApp(String id) {
    for (final a in _s.apps) {
      if (a.id == id) {
        _s.launch(a);
        return;
      }
    }
    debugPrint('widgets: $id is not installed');
  }

  @override
  void notify(String title, String body, {String app = 'Forge Widgets', String icon = 'org.forgeos.widgets'}) {
    Process.run('gdbus', [
      'call', '--session', '--timeout', '5',
      '--dest', 'org.freedesktop.Notifications',
      '--object-path', '/org/freedesktop/Notifications',
      '--method', 'org.freedesktop.Notifications.Notify',
      app, '0', icon, title, body, '[]', "{'urgency': <byte 1>}", '0',
    ]).then((r) {
      if (r.exitCode != 0) debugPrint('widgets: notification not sent: ${r.stderr}');
    }, onError: (Object e) => debugPrint('widgets: notification not sent: $e'));
  }

  void focusEnded(FocusPhase ended, FocusState next) => ended == FocusPhase.work
      ? notify('Focus done', 'Time for a ${next.restMinutes} minute break.', app: 'Focus timer')
      : notify('Break over', 'Ready for ${next.workMinutes} minutes of focus?', app: 'Focus timer');

  @override
  void openOptions(WidgetSpec spec) {
    final r = WidgetsStore.instance.optionsRequest;
    r.value = null;
    r.value = spec;
  }

  final _fields = <Object>{};

  @override
  void wantKeyboard(Object field, bool wanted) {
    wanted ? _fields.add(field) : _fields.remove(field);
    _s.setWidgetsTyping(_fields.isNotEmpty);
  }

  @override
  Listenable get keyboardLost => _s.widgetsBlur;
}
