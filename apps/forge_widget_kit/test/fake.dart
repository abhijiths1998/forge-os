// Stand-ins for the desktop: data with nothing real in it, and a temporary
// home for the files.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

class FakeData extends WidgetData {
  FakeData({this.dark = true});
  final bool dark;
  final tick = ValueNotifier<int>(0);
  final lost = ValueNotifier<int>(0);
  final said = <String>[];
  final wanting = <Object>{};

  @override
  late final ForgePalette palette = ForgePalette.of(ForgeTheme(id: 't', name: 't', dark: dark));
  @override
  bool get clock24H => true;
  @override
  SystemSample? system = const SystemSample(cpuPercent: 23, cpuMhz: 3200, memUsedMb: 6100, memTotalMb: 16000, uptimeSecs: 7200, load1: 0.8, gpuPercent: 8, gpuMemUsedMb: 900, gpuPowerW: 14);
  @override
  ThermalSample? thermal = const ThermalSample(cpuTemp: 55, gpuTemp: 48, available: true, profiles: ['quiet', 'balanced'], profile: 'balanced');
  @override
  BatterySample? battery = const BatterySample(available: true, percent: 82, minutesLeft: 190);
  @override
  PowerSample? power = const PowerSample(available: true, profiles: ['power-saver', 'balanced', 'performance'], active: 'balanced');
  @override
  HistorySample get history => const HistorySample(cpu: [10, 30, 20, 40], mem: [38, 38, 39, 38], gpu: [0, 5, 2, 8], cpuTemp: [50, 52, 55, 55]);
  @override
  Listenable readings(WidgetPlace place) => tick;
  @override
  bool covered(WidgetPlace place) => false;
  @override
  void setThermalProfile(String profile) {}
  @override
  void setPowerProfile(String profile) {}
  @override
  void openRole(String role) => said.add('role $role');
  @override
  void openApp(String id) => said.add('app $id');
  @override
  void notify(String title, String body, {String app = '', String icon = ''}) => said.add(title);
  @override
  void openOptions(WidgetSpec spec) => said.add('options ${spec.kind}');
  @override
  void wantKeyboard(Object field, bool wanted) => wanted ? wanting.add(field) : wanting.remove(field);
  @override
  Listenable get keyboardLost => lost;
}

/// A home of its own for one test.
Directory tempHome() {
  final d = Directory.systemTemp.createTempSync('widgets-test');
  WidgetPaths.configOverride = '${d.path}/config';
  WidgetPaths.dataOverride = '${d.path}/data';
  return d;
}
