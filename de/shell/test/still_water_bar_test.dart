// The right pill: temperatures beside the loads, and room for them.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;
import 'package:forge_widget_kit/forge_widget_kit.dart' show tickingClock;
import 'package:hearth_shell/services/access.dart';
import 'package:hearth_shell/services/net_speed.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/services/surfaces.dart';
import 'package:hearth_shell/surfaces/still_water_bar.dart';

class _Panel extends Fake implements bridge.Panel {
  _Panel(this.showTemperature, this.showSystemStats);
  @override
  final bool showTemperature;
  @override
  String get style => 'still-water';
  @override
  final bool showSystemStats;
  @override
  bool get clock24H => false;
  // The widest the clock gets.
  @override
  bool get clockSeconds => true;
}

class _Config extends Fake implements bridge.Config {
  _Config(bool temps, {bool stats = true}) : panel = _Panel(temps, stats);
  @override
  final bridge.Panel panel;
}

// Everything the pill can hold, at its widest.
bridge.DaemonState _state({double? cpuTemp = 100, double? gpuTemp = 100, double cpu = 100, int volume = 60, bridge.FocusMode? focus}) => bridge.DaemonState(
      focus: focus,
      network: const bridge.Network(available: true, wifiEnabled: true, wired: false, ssid: 'Home', signal: 80, networks: []),
      bluetooth: const bridge.Bluetooth(available: true, enabled: true, scanning: false, discoverable: false, name: 'pc', devices: []),
      audio: bridge.Audio(available: true, volume: volume, muted: false, micVolume: 50, micMuted: false, sinks: const [], sources: const []),
      brightness: const bridge.Brightness(available: true, percent: 70, device: 'fake'),
      battery: const bridge.Battery(available: true, percent: 100, charging: false, plugged: false),
      power: const bridge.PowerProfiles(available: true, active: 'balanced', profiles: ['balanced']),
      thermal: bridge.Thermal(
          available: true, profile: 'balanced', profiles: const [], cpuTemp: cpuTemp, gpuTemp: gpuTemp, fansRpm: Uint32List(0), heldByGame: false),
      system: bridge.SystemStats(
          cpuPercent: cpu, perCore: Float64List(8), cpuMhz: 2000, memUsedMb: 65000, memTotalMb: 65536, swapUsedMb: 0, uptimeSecs: 60, load1: 0.1,
          gpuPercent: 99),
      dnd: true,
      dark: true,
      notifications: const [],
    );

void main() {
  final s = ShellState.instance;

  // The real typeface: the test font is far wider than what is shown.
  setUpAll(() async {
    final font = File('fonts/PlusJakartaSans-Variable.ttf').readAsBytesSync();
    await (FontLoader('Plus Jakarta Sans')..addFont(Future.value(ByteData.sublistView(font)))).load();
  });
  // The widest date and time (the digits of this typeface differ in width).
  setUp(() => tickingClock = () => DateTime(2026, 12, 30, 10));
  tearDown(() {
    tickingClock = DateTime.now;
    s.system = null;
    s.config = null;
    s.keepAwake = false;
    Access.instance.reset();
  });

  final centre = GlobalKey(), right = GlobalKey();

  Future<void> pump(WidgetTester t, double width, {bool temps = true, bridge.DaemonState? state}) async {
    t.view.physicalSize = Size(width, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    NetSpeed.instance.rate = const NetRate(999 * 1048576, 999 * 1048576);
    s.config = _Config(temps);
    s.system = state ?? _state();
    s.keepAwake = true;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: StillWaterBar(key: UniqueKey(), leftKey: GlobalKey(), centreKey: centre, rightKey: right))));
  }

  // Space between the clock's pill and the right one.
  double gap(WidgetTester t) => t.getRect(find.byKey(right)).left - t.getRect(find.byKey(centre)).right;

  String tip(WidgetTester t) =>
      t.widgetList<Tooltip>(find.byType(Tooltip)).map((w) => w.message!).singleWhere((m) => m.contains('Quench'));

  testWidgets('temperatures show beside the loads, dimmer, and in the tooltip', (t) async {
    await pump(t, 1920, state: _state(cpuTemp: 61.6, gpuTemp: 55));
    expect(find.text('62°'), findsOneWidget);
    expect(find.text('55°'), findsOneWidget);
    expect(t.widget<Text>(find.text('62°')).style!.color!.a, lessThan(1));
    expect(tip(t), contains('CPU 100% 62° · GPU 99% 55°'));
  });

  testWidgets('the setting turns them off', (t) async {
    await pump(t, 1920, temps: false);
    expect(find.textContaining('°'), findsNothing);
    expect(tip(t), isNot(contains('°')));
  });

  testWidgets('a missing sensor shows nothing', (t) async {
    await pump(t, 1920, state: _state(cpuTemp: null, gpuTemp: null));
    expect(find.textContaining('°'), findsNothing);
    expect(find.textContaining('--'), findsNothing);
    expect(tip(t), contains('CPU 100% · GPU 99% ·'));
  });

  // All that the pill can hold, at its widest, from a full screen to a small one.
  for (final temps in [true, false]) {
    testWidgets('the pill keeps clear of the clock, temperatures ${temps ? 'on' : 'off'}', (t) async {
      for (final width in [1920.0, 1650.0, 1600.0, 1536.0, 1440.0, 1366.0, 1340.0, 1280.0, 1200.0]) {
        await pump(t, width, temps: temps);
        expect(t.takeException(), isNull, reason: '$width');
        expect(gap(t), greaterThan(8), reason: '$width');
      }
    });
  }

  // The dot takes its room from the figures, never from the clock.
  testWidgets('the dot fits beside the widest clock', (t) async {
    Access.instance.apply(bridge.AccessEvent(kind: bridge.AccessKind.inUse, source: '', withdrawn: BigInt.zero, uses: const [
      bridge.AccessUse(app: 'org.example.a', name: 'Huddle', permission: 'camera', ending: false),
      bridge.AccessUse(app: 'org.example.a', name: 'Huddle', permission: 'microphone', ending: false),
    ]));
    for (final temps in [true, false]) {
      for (final width in [1920.0, 1650.0, 1600.0, 1536.0, 1440.0, 1366.0, 1340.0, 1280.0, 1200.0]) {
        await pump(t, width, temps: temps);
        expect(find.byKey(const ValueKey('in-use')), findsOneWidget, reason: '$width');
        expect(t.takeException(), isNull, reason: '$width');
        expect(gap(t), greaterThan(8), reason: '$width $temps');
      }
    }
    await pump(t, 1920);
    expect(find.text('Camera and microphone'), findsOneWidget);
    Access.instance.reset();
    await pump(t, 1920);
    expect(find.byKey(const ValueKey('in-use')), findsNothing);
  });

  testWidgets('temperatures and the upload figure give way as room shrinks', (t) async {
    Future<(int, int)> shown(double width) async {
      await pump(t, width);
      return (find.textContaining('°').evaluate().length, find.textContaining('999M/s').evaluate().length);
    }

    expect(await shown(1920), (2, 2));
    expect(await shown(1536), (2, 1));
    expect(await shown(1366), (1, 1));
    expect(await shown(1280), (1, 1));
    expect(await shown(1200), (0, 1));
  });

  test('figures alone redraw the panel only so often', () {
    s.config = _Config(true);
    s.statsPace = const Duration(hours: 1);
    addTearDown(() => s.statsPace = Duration.zero);
    NetSpeed.instance.rate = null;
    var builds = 0;
    void count() => builds++;
    final panel = surfaceChanges('panel')..addListener(count);
    addTearDown(() => panel.removeListener(count));
    s.statsPace = Duration.zero;
    s.daemonEvent(_state(cpu: 10));
    s.statsPace = const Duration(hours: 1);
    builds = 0;
    for (final cpu in [40.0, 80.0, 20.0]) {
      s.daemonEvent(_state(cpu: cpu));
    }
    expect(builds, 0);
    s.statsPace = Duration.zero;
    s.daemonEvent(_state(cpu: 50));
    expect(builds, 1);
  });

  test('background chatter reads as nothing', () {
    expect(panelRate(9 * 1024), '0K/s');
    expect(panelRate(40 * 1024), '40K/s');
  });

  testWidgets('the panel is rebuilt when a figure moves, not for jitter', (t) async {
    s.config = _Config(true);
    s.statsPace = Duration.zero;
    var builds = 0;
    void count() => builds++;
    final panel = surfaceChanges('panel')..addListener(count);
    addTearDown(() => panel.removeListener(count));
    NetSpeed.instance.rate = null;
    Future<int> after({required double cpu, double temp = 60}) async {
      final before = builds;
      s.daemonEvent(_state(cpuTemp: temp, cpu: cpu));
      return builds - before;
    }

    await after(cpu: 10);
    expect(await after(cpu: 20), 1, reason: 'load');
    expect(await after(cpu: 20, temp: 65), 1, reason: 'temperature');
    // Each event samples the real network, whose figure may move by itself:
    // take a tick on which it did not.
    for (var tries = 0;; tries++) {
      final net = NetSpeed.instance.displayKey;
      final built = await after(cpu: 21, temp: 65);
      if (NetSpeed.instance.displayKey == net) {
        expect(built, 0, reason: 'jitter');
        break;
      }
      expect(tries, lessThan(50), reason: 'the network never held still');
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
    }
  });

  test('with the load figures hidden, their ticks rebuild nothing', () {
    s.config = _Config(true, stats: false);
    var builds = 0;
    void count() => builds++;
    final panel = surfaceChanges('panel')..addListener(count);
    addTearDown(() => panel.removeListener(count));
    s.daemonEvent(_state(cpu: 10));
    builds = 0;
    for (final cpu in [90.0, 5.0, 60.0]) {
      s.daemonEvent(_state(cpu: cpu, cpuTemp: cpu, gpuTemp: cpu));
    }
    expect(builds, 0);
    // What the panel does show still gets there.
    s.daemonEvent(_state(volume: 0));
    expect(builds, 1);
  });

  test('a network sample close on the last one keeps its figure', () {
    final net = NetSpeed.instance;
    final at = DateTime(2030);
    net.sample(at: at);
    net.rate = const NetRate(5, 5);
    net.sample(at: at.add(const Duration(milliseconds: 50)));
    expect(net.rate!.down, 5);
  });

}
