import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;
import 'package:forge_bridge/forge_bridge.dart' show RustLib;
import 'package:forge_bridge/src/rust/frb_generated.dart' show RustLibApi;
import 'package:hearth_shell/services/panes.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/surfaces/calendar.dart';
import 'package:hearth_shell/surfaces/launcher.dart';
import 'package:hearth_shell/surfaces/overlay.dart';
import 'package:hearth_shell/surfaces/quick_settings.dart';
import 'package:hearth_shell/surfaces/still_water_bar.dart';

bridge.DesktopApp app(String id, String name) => bridge.DesktopApp(
    id: id, name: name, genericName: '', comment: '', exec: 'true', iconPath: '', keywords: const [], categories: const [], terminal: false, wmClass: '');

final daemon = bridge.DaemonState(
  network: const bridge.Network(available: true, wifiEnabled: true, wired: false, ssid: 'Home 5G', signal: 80, networks: []),
  bluetooth: const bridge.Bluetooth(available: true, enabled: true, scanning: false, discoverable: false, name: 'pc', devices: []),
  audio: const bridge.Audio(available: true, volume: 60, muted: false, micVolume: 50, micMuted: false, sinks: [], sources: []),
  brightness: const bridge.Brightness(available: true, percent: 70, device: 'fake'),
  battery: const bridge.Battery(available: true, percent: 82, charging: false, plugged: false),
  power: const bridge.PowerProfiles(available: true, active: 'balanced', profiles: ['power-saver', 'balanced', 'performance']),
  thermal: bridge.Thermal(available: false, profile: 'balanced', profiles: const [], fansRpm: Uint32List(0), heldByGame: false),
  system: bridge.SystemStats(
      cpuPercent: 4, perCore: Float64List(8), cpuMhz: 2000, memUsedMb: 4000, memTotalMb: 16000, swapUsedMb: 0, uptimeSecs: 60, load1: 0.1),
  dnd: false,
  dark: true,
  notifications: const [],
);

// The bridge calls the launcher makes while you type a letter.
class _Api extends Fake implements RustLibApi {
  @override
  String? crateApiCalcCalculate({required String expr}) => null;
  @override
  void crateApiAskCancelTextSearch({required BigInt seq}) {}
}

void main() {
  RustLib.initMock(api: _Api());
  final s = ShellState.instance;
  late List<bridge.GlassPane> panes;

  setUp(() {
    Panes.reset();
    panes = [];
    Panes.sender = (seq, p) async => panes = p;
    s.popup = Popup.none;
    s.apps = [];
    s.system = null;
  });
  tearDown(() => s.popup = Popup.none);

  Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));
  // The surface reads ShellState, as main.dart rebuilds it on each change.
  Widget overlay() => host(ListenableBuilder(listenable: s, builder: (_, _) => OverlaySurface()));

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 4; i++) {
      await t.pump();
    }
  }

  Future<void> screen(WidgetTester t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  testWidgets('a dismissed popup stays, closed, for the compositor to fade', (t) async {
    await screen(t);
    s.popup = Popup.launcher;
    await t.pumpWidget(overlay());
    await frames(t);
    expect(panes.single.open, isTrue);

    s.popup = Popup.none;
    await t.pumpWidget(overlay());
    await frames(t);
    expect(find.byType(Launcher), findsOneWidget);
    expect(panes.single.open, isFalse);

    await t.pump(const Duration(seconds: 1));
    await frames(t);
    expect(find.byType(Launcher), findsNothing);
    expect(panes, isEmpty);
  });

  testWidgets('the launcher lists apps and typing narrows them', (t) async {
    await screen(t);
    s.apps = [app('files', 'Files'), app('music', 'Music')];
    await t.pumpWidget(host(const Center(child: Launcher())));
    await frames(t);
    expect(panes.single.id, PaneId.launcher);
    await t.enterText(find.byType(EditableText), 'm');
    await t.pump();
    expect(find.text('Music'), findsOneWidget);
    expect(find.text('Files'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('quick settings say when there is no daemon, then show the toggles', (t) async {
    await screen(t);
    await t.pumpWidget(host(const Align(alignment: Alignment.topRight, child: QuickSettings())));
    await frames(t);
    expect(find.textContaining('hearth-daemon'), findsOneWidget);
    s.system = daemon;
    await t.pumpWidget(host(Align(alignment: Alignment.topRight, child: QuickSettings(key: UniqueKey()))));
    await frames(t);
    expect(panes.single.id, PaneId.quickSettings);
    for (final label in ['Wi-Fi', 'Home 5G', 'Bluetooth', 'Dark mode', 'Balanced']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the middle pill opens the calendar, not notifications', (t) async {
    await screen(t);
    await t.pumpWidget(host(StillWaterBar(leftKey: GlobalKey(), centreKey: GlobalKey(), rightKey: GlobalKey())));
    await frames(t);
    await t.tapAt(const Offset(960, 31));
    await frames(t);
    expect(s.popup, Popup.calendar);
  });

  testWidgets('the calendar sits in the middle and reaches notifications', (t) async {
    await screen(t);
    s.popup = Popup.calendar;
    await t.pumpWidget(overlay());
    await frames(t);
    expect(find.byType(CalendarPopup), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget); // the button inside the calendar
    final pane = panes.singleWhere((p) => p.id == PaneId.calendar);
    expect((pane.rect.x + pane.rect.w / 2).round(), 960);
    expect(pane.rect.y, greaterThan(50));

    await t.tap(find.byKey(const ValueKey('calendar-notifications')));
    await frames(t);
    expect(s.popup, Popup.notifications);
  });
}
