// Focus on the desktop: the panel's chip, quick settings, the question before
// a distracting app and the summary at the end.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;
import 'package:forge_bridge/forge_bridge.dart' show RustLib;
import 'package:forge_bridge/src/rust/frb_generated.dart' show RustLibApi;
import 'package:hearth_shell/services/focus.dart';
import 'package:hearth_shell/services/panes.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/services/surfaces.dart';
import 'package:hearth_shell/surfaces/focus.dart';
import 'package:hearth_shell/surfaces/overlay.dart';
import 'package:hearth_shell/surfaces/quick_settings.dart';
import 'package:hearth_shell/surfaces/still_water_bar.dart';

/// Records what the shell asks of the daemon, the compositor and the launcher.
class _Api extends Fake implements RustLibApi {
  final daemon = <bridge.Request>[], comp = <bridge.Request>[];
  final launched = <String>[];

  @override
  Future<bridge.Reply> crateApiIpcDaemonRequest({required bridge.Request req}) async {
    daemon.add(req);
    return const bridge.Reply.ok();
  }

  @override
  Future<bridge.Reply> crateApiIpcCompRequest({required bridge.Request req}) async {
    comp.add(req);
    return const bridge.Reply.ok();
  }

  @override
  Future<void> crateApiAppsLaunchApp({required bridge.DesktopApp app, required String terminal}) async => launched.add(app.id);

  @override
  String? crateApiCalcCalculate({required String expr}) => null;
}

class _Panel extends Fake implements bridge.Panel {
  @override
  String get style => 'still-water';
  @override
  bool get showSystemStats => true;
  @override
  bool get showTemperature => true;
  @override
  bool get clock24H => true;
  @override
  bool get clockSeconds => false;
}

class _Apps extends Fake implements bridge.DefaultApps {
  @override
  String get terminal => 'meniscus';
}

class _Config extends Fake implements bridge.Config {
  @override
  final bridge.Panel panel = _Panel();
  @override
  final bridge.DefaultApps defaultApps = _Apps();
  @override
  List<bridge.FocusProfile> get focusProfiles => [
        profile('Deep work', minutes: 90),
        profile('Study', minutes: 120, work: 25, days: ['mon', 'tue', 'wed', 'thu', 'fri']),
      ];
}

bridge.FocusProfile profile(String name, {int minutes = 0, int work = 0, List<String> days = const []}) => bridge.FocusProfile(
    name: name, minutes: minutes, allowUrgent: true, allowApps: const [], allowPeople: const [], distracting: const [],
    workMinutes: work, breakMinutes: 5, days: days, start: '09:00', end: '17:00');

bridge.FocusMode mode({String name = 'Deep work', int? left = 42, bool onBreak = false, int? phase, int held = 0}) => bridge.FocusMode(
    profile: name,
    sinceMs: 0,
    untilMs: left == null ? null : DateTime(2027, 1, 4, 17, 30).millisecondsSinceEpoch,
    minutesLeft: left,
    onBreak: onBreak,
    phaseMinutesLeft: phase,
    held: held,
    distracting: const ['org.telegram.desktop', 'com.discordapp.Discord'],
    scheduled: false);

bridge.DaemonState state([bridge.FocusMode? focus]) => bridge.DaemonState(
      network: const bridge.Network(available: true, wifiEnabled: true, wired: false, ssid: 'Home', signal: 80, networks: []),
      bluetooth: const bridge.Bluetooth(available: true, enabled: true, scanning: false, discoverable: false, name: 'pc', devices: []),
      audio: const bridge.Audio(available: true, volume: 60, muted: false, micVolume: 50, micMuted: false, sinks: [], sources: []),
      brightness: const bridge.Brightness(available: true, percent: 70, device: 'fake'),
      battery: const bridge.Battery(available: true, percent: 82, charging: false, plugged: false),
      power: const bridge.PowerProfiles(available: true, active: 'balanced', profiles: ['balanced']),
      thermal: bridge.Thermal(available: false, profile: 'balanced', profiles: const [], fansRpm: Uint32List(0), heldByGame: false),
      system: bridge.SystemStats(
          cpuPercent: 4, perCore: Float64List(8), cpuMhz: 2000, memUsedMb: 4000, memTotalMb: 16000, swapUsedMb: 0, uptimeSecs: 60, load1: 0.1),
      dnd: false,
      dark: true,
      notifications: const [],
      focus: focus,
    );

bridge.DesktopApp app(String id, String name) => bridge.DesktopApp(
    id: id, name: name, genericName: '', comment: '', exec: 'true', iconPath: '', keywords: const [], categories: const [], terminal: false, wmClass: '');

bridge.Toplevel window(int id, String appId) => bridge.Toplevel(
    id: id, appId: appId, title: appId, workspace: 1, focused: false, minimized: false, maximized: false, fullscreen: false, xwayland: false, attention: false);

void main() {
  final api = _Api();
  RustLib.initMock(api: api);
  final s = ShellState.instance;
  late List<bridge.GlassPane> panes;

  setUpAll(() async {
    final font = File('fonts/PlusJakartaSans-Variable.ttf').readAsBytesSync();
    await (FontLoader('Plus Jakarta Sans')..addFont(Future.value(ByteData.sublistView(font)))).load();
  });
  setUp(() {
    Panes.reset();
    panes = [];
    Panes.sender = (seq, p) async => panes = p;
    api.daemon.clear();
    api.comp.clear();
    api.launched.clear();
    s.popup = Popup.none;
    s.focusAsk = null;
    s.quickFocus = false;
    s.toasts.clear();
    s.config = _Config();
    s.apps = [app('org.telegram.desktop', 'Telegram'), app('files', 'Files')];
    s.system = null;
  });

  Widget host(Widget child) => MaterialApp(home: Scaffold(body: ListenableBuilder(listenable: s, builder: (_, _) => child)));
  Widget overlay() => MaterialApp(home: Scaffold(body: ListenableBuilder(listenable: s, builder: (_, _) => OverlaySurface())));

  Future<void> screen(WidgetTester t, [Size size = const Size(1920, 1080)]) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  /// Lets the overlay's hide timer and the toasts run out.
  Future<void> finish(WidgetTester t) async {
    s.closePopup();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  }

  test('the words for the time, and which apps are distracting', () {
    expect(focusLine(mode()), 'Deep work · 42 min');
    expect(focusLine(mode(left: 90)), 'Deep work · 1 h 30 min');
    expect(focusLine(mode(left: null)), 'Deep work');
    expect(focusLine(mode(name: 'Study', left: null, phase: 12)), 'Study · break in 12 min');
    expect(focusLine(mode(onBreak: true, phase: 4)), 'Break · 4 min');
    const list = ['org.telegram.desktop', 'com.discordapp.Discord'];
    for (final id in ['org.telegram.desktop', 'discord', 'Discord', 'telegram']) {
      expect(isDistracting(list, [id]), isTrue, reason: id);
    }
    expect(isDistracting(list, ['desktop', 'files', '', null]), isFalse);
  });

  test('a held notification draws nothing; a new minute draws the panel', () {
    var drawn = 0;
    final changes = surfaceChanges('panel');
    void count() => drawn++;
    s.daemonEvent(state(mode()));
    changes.addListener(count);
    s.daemonEvent(state(mode(held: 3)));
    expect(drawn, 0);
    s.daemonEvent(state(mode(left: 41, held: 3)));
    expect(drawn, 1);
    changes.removeListener(count);
    s.daemonEvent(state());
  });

  testWidgets('the panel says what is on and the time left, clear of the clock', (t) async {
    final centre = GlobalKey(), right = GlobalKey();
    Widget bar() => host(StillWaterBar(key: UniqueKey(), leftKey: GlobalKey(), centreKey: centre, rightKey: right));
    await screen(t);
    s.system = state();
    await t.pumpWidget(bar());
    expect(find.byType(FocusChip), findsNothing);
    for (final width in [1920.0, 1600.0, 1366.0, 1200.0]) {
      await screen(t, Size(width, 800));
      s.system = state(mode(name: 'A very long profile name indeed', left: 90));
      await t.pumpWidget(bar());
      expect(find.byType(FocusChip), findsOneWidget, reason: '$width');
      expect(t.takeException(), isNull, reason: '$width');
      expect(t.getRect(find.byKey(right)).left - t.getRect(find.byKey(centre)).right, greaterThan(8), reason: '$width');
    }
    await screen(t);
    s.system = state(mode());
    await t.pumpWidget(bar());
    expect(find.text('Deep work · 42 min'), findsOneWidget);
    // The chip opens the Focus page.
    await t.tap(find.byType(FocusChip));
    expect((s.popup, s.quickFocus), (Popup.quickSettings, true));
    await finish(t);
  });

  testWidgets('quick settings turn it on and off, with the pointer and the keyboard', (t) async {
    await screen(t);
    s.system = state();
    // Built again on each change, as the overlay does.
    // ignore: prefer_const_constructors
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ListenableBuilder(listenable: s, builder: (_, _) => Align(alignment: Alignment.topRight, child: QuickSettings())))));
    await settle(t);
    expect(find.text('Off'), findsWidgets);
    await t.tap(find.byKey(const ValueKey('switch-Focus')));
    expect(api.daemon.single, const bridge.Request.setFocus(enabled: true, profile: ''));

    await t.tap(find.text('Focus'));
    await settle(t);
    expect(find.text('1 h 30 min'), findsOneWidget);
    expect(find.text('2 h · 25/5 breaks · 09:00 weekdays'), findsOneWidget);
    await t.tap(find.text('25 min'));
    await t.pump();
    await t.tap(find.text('Study'));
    expect(api.daemon.last, const bridge.Request.setFocus(enabled: true, profile: 'Study', minutes: 25));

    // Tab and Enter reach everything.
    api.daemon.clear();
    for (var i = 0; i < 12 && api.daemon.isEmpty; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
    }
    expect(api.daemon.whereType<bridge.Request_SetFocus>(), isNotEmpty);

    s.system = state(mode(held: 3));
    s.daemonEvent(s.system!);
    await settle(t);
    expect(find.text('42 min left'), findsOneWidget);
    expect(find.text('Ends 17:30 · 3 held for later'), findsOneWidget);
    await t.tap(find.text('Turn off'));
    expect(api.daemon.last, const bridge.Request.setFocus(enabled: false, profile: ''));
    await finish(t);
  });

  testWidgets('a distracting app is asked about before it opens', (t) async {
    await screen(t);
    final telegram = s.apps.first;
    s.daemonEvent(state(mode()));
    await t.pumpWidget(overlay());
    // Others open as ever.
    await s.launch(s.apps.last);
    expect(api.launched, ['files']);

    await s.launch(telegram);
    await settle(t);
    expect(find.text('You are in Focus'), findsOneWidget);
    expect(find.text('Telegram is on your distracting list. 42 min to go.'), findsOneWidget);
    expect(panes.where((p) => p.id == PaneId.focusAsk), hasLength(1));
    // Enter takes the safe one.
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    expect((s.popup, api.launched.length), (Popup.none, 1));

    await s.launch(telegram);
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(api.launched.length, 1);

    await s.launch(telegram);
    await settle(t);
    await t.tap(find.text('Open anyway'));
    await settle(t);
    expect(api.launched, ['files', 'org.telegram.desktop']);
    // Said once, not asked again.
    await s.launch(telegram);
    expect(api.launched.length, 3);
    expect(api.comp.whereType<bridge.Request_CloseWindow>(), isEmpty);
    s.daemonEvent(state());
    await finish(t);
  });

  testWidgets('a window that opens by itself is asked about; Back minimises it', (t) async {
    await screen(t);
    s.daemonEvent(state(mode()));
    s.compEvent(bridge.Event.toplevels(toplevels: [window(1, 'files')]));
    await t.pumpWidget(overlay());
    expect(s.popup, Popup.none);
    s.compEvent(bridge.Event.toplevels(toplevels: [window(1, 'files'), window(2, 'discord')]));
    await settle(t);
    expect(find.text('You are in Focus'), findsOneWidget);
    await t.tap(find.text('Back'));
    await settle(t);
    expect(api.comp.whereType<bridge.Request_MinimizeWindow>().single.window, 2);
    expect(api.comp.whereType<bridge.Request_CloseWindow>(), isEmpty);

    // On a break, or with Focus off, nothing is asked.
    s.daemonEvent(state(mode(onBreak: true, phase: 4)));
    s.compEvent(bridge.Event.toplevels(toplevels: [window(3, 'discord')]));
    expect(s.popup, Popup.none);
    s.daemonEvent(state());
    s.compEvent(bridge.Event.toplevels(toplevels: [window(4, 'discord')]));
    expect(s.popup, Popup.none);
    await finish(t);
  });

  testWidgets('the summary waits to be seen and leads to what was held', (t) async {
    await screen(t);
    s.daemonEvent(state());
    s.compEvent(bridge.Event.notification(
        notification: bridge.Notification(
            id: 9,
            appName: 'Focus',
            appIcon: 'forge-focus',
            summary: 'Focus ended',
            body: 'Deep work · 45 min, 3 held: Chat 2, Mail 1.',
            actions: const [bridge.NotificationAction(key: 'default', label: 'Show')],
            urgency: 1,
            timeMs: 0,
            timeoutMs: 0)));
    await t.pumpWidget(overlay());
    await t.pump(const Duration(seconds: 60));
    await settle(t);
    expect(find.textContaining('3 held'), findsOneWidget);
    await t.tap(find.text('Focus ended'));
    await settle(t);
    expect(s.popup, Popup.notifications);
    expect(api.daemon.first, const bridge.Request.notificationAction(id: 9, action: 'default'));
    await finish(t);
  });
}
