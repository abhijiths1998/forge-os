// The start menu and the app launcher: what opens them, the keyboard, the
// kinds, the pins and the question before a restart. Power actions only ever
// reach the fake bridge below.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;
import 'package:forge_bridge/forge_bridge.dart' show RustLib;
import 'package:forge_bridge/src/rust/frb_generated.dart' show RustLibApi;
import 'package:hearth_shell/services/catalog.dart';
import 'package:hearth_shell/services/panes.dart';
import 'package:hearth_shell/services/recent.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/services/start_pins.dart';
import 'package:hearth_shell/surfaces/app_launcher.dart';
import 'package:hearth_shell/surfaces/launcher.dart';
import 'package:hearth_shell/surfaces/overlay.dart';
import 'package:hearth_shell/surfaces/start_menu.dart';
import 'package:hearth_shell/surfaces/still_water_bar.dart';
import 'package:hearth_shell/widgets/glide.dart';

bridge.DesktopApp app(String id, String name, {List<String> categories = const [], String generic = ''}) => bridge.DesktopApp(
    id: id, name: name, genericName: generic, comment: '', exec: 'true', iconPath: '', keywords: const [], categories: categories, terminal: false, wmClass: '');

final installed = [
  app('org.forgeos.ingot', 'Ingot'),
  app('org.forgeos.prospector', 'Prospector'),
  app('org.forgeos.meniscus', 'Meniscus'),
  app('org.forgeos.etch', 'Etch'),
  app('org.forgeos.firebrand', 'Firebrand'),
  app('org.example.paint', 'Paint', categories: ['Graphics']),
  app('org.example.chess', 'Chess', categories: ['Game']),
  app('org.example.mail', 'Postbox', categories: ['Network', 'Email']),
  for (var i = 0; i < 12; i++) app('org.example.tool$i', 'Tool $i', categories: ['Utility']),
];

/// Everything that would leave the shell, in the order it was asked.
final asked = <Object>[];

class _Api extends Fake implements RustLibApi {
  @override
  String? crateApiCalcCalculate({required String expr}) => null;
  @override
  void crateApiAskCancelTextSearch({required BigInt seq}) {}
  @override
  Future<List<bridge.DesktopApp>> crateApiAppsDesktopApps({required String iconTheme}) async => installed;
  @override
  Future<void> crateApiAppsLaunchApp({required bridge.DesktopApp app, required String terminal}) async => asked.add(app.id);
  @override
  void crateApiAppsOpenPath({required String path}) => asked.add(path);
  @override
  Future<bridge.Reply> crateApiIpcCompRequest({required bridge.Request req}) async {
    asked.add(req);
    return const bridge.Reply.ok();
  }

  @override
  Future<bridge.Reply> crateApiIpcDaemonRequest({required bridge.Request req}) async {
    asked.add(req);
    return const bridge.Reply.ok();
  }
}

void main() {
  RustLib.initMock(api: _Api());
  final s = ShellState.instance;
  late Directory dir;
  late List<bridge.GlassPane> panes;

  setUp(() {
    Panes.reset();
    panes = [];
    Panes.sender = (seq, p) async => panes = p;
    dir = Directory.systemTemp.createTempSync('start');
    s.startPinsFile = File('${dir.path}/start-menu.json');
    s.loadPins();
    s.popup = Popup.none;
    s.apps = installed;
    s.system = null;
    asked.clear();
    StartMenu.recentFiles = () async => [RecentFile('/home/x/Documents/Budget.ods', DateTime.now())];
  });
  tearDown(() {
    s.popup = Popup.none;
    s.holdEscape = null;
    dir.deleteSync(recursive: true);
  });

  Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));
  Widget overlay({bool reduced = false}) => MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: ListenableBuilder(listenable: s, builder: (_, _) => OverlaySurface()),
            ),
          ),
        ),
      );

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> open(WidgetTester t, Popup popup, {Size size = const Size(1920, 1080), bool reduced = false}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    s.popup = popup;
    await t.pumpWidget(overlay(reduced: reduced));
    await frames(t);
  }

  Future<void> done(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await frames(t);
  }

  Finder menuText(String text) => find.descendant(of: find.byType(StartMenu), matching: find.text(text));
  Finder appCell(String id) => find.descendant(of: find.byType(AppLauncher), matching: find.byKey(ValueKey('app-$id')));
  List<bridge.Request> requests() => asked.whereType<bridge.Request>().toList();

  group('what opens them', () {
    test('Super is the app launcher, Super+Space the search; again closes, one at a time', () {
      void say(bridge.ShellAction a) => s.compEvent(bridge.Event.shell(action: a));
      say(bridge.ShellAction.superTap);
      expect(s.popup, Popup.apps);
      say(bridge.ShellAction.superTap);
      expect(s.popup, Popup.none);
      say(bridge.ShellAction.toggleLauncher);
      expect(s.popup, Popup.launcher);
      say(bridge.ShellAction.superTap);
      expect(s.popup, Popup.apps);
      s.toggle(Popup.start);
      expect(s.popup, Popup.start);
      s.closePopup();
    });

    testWidgets('the logo opens the start menu and closes it; right click the shortcuts', (t) async {
      t.view.physicalSize = const Size(1920, 1080);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(host(StillWaterBar(leftKey: GlobalKey(), centreKey: GlobalKey(), rightKey: GlobalKey())));
      final mark = find.byKey(const ValueKey('forge-mark'));
      await t.tap(mark);
      expect(s.popup, Popup.start);
      await t.tap(mark);
      expect(s.popup, Popup.none);
      await t.tap(mark, buttons: kSecondaryButton);
      expect(s.popup, Popup.shortcuts);
      await done(t);
    });

    testWidgets('one panel is on screen, and Escape closes it', (t) async {
      for (final popup in [Popup.start, Popup.apps]) {
        await open(t, popup);
        expect(find.byType(StartMenu), popup == Popup.start ? findsOneWidget : findsNothing);
        expect(find.byType(AppLauncher), popup == Popup.apps ? findsOneWidget : findsNothing);
        expect(find.byType(Launcher), findsNothing);
        await press(t, LogicalKeyboardKey.escape);
        expect(s.popup, Popup.none);
        await done(t);
      }
    });
  });

  group('the start menu', () {
    testWidgets('holds the installed default pins, the recent file, places and the footer', (t) async {
      await open(t, Popup.start);
      expect(s.startApps().map((a) => a.name), ['Ingot', 'Prospector', 'Meniscus', 'Etch', 'Firebrand']);
      for (final text in ['Pinned', 'All apps', 'Etch', 'Notes', 'Game library', 'Recent files', 'Budget.ods', 'Documents, edited today', 'Home', 'Updates', 'Lock', 'Sleep', 'Restart', 'Shut down']) {
        expect(menuText(text), findsOneWidget, reason: text);
      }
      final pane = panes.singleWhere((p) => p.id == PaneId.start);
      expect((pane.rect.x, pane.rect.y, pane.rect.w), (14, 62, 800));
      await done(t);
    });

    testWidgets('fits a 1280x800 screen', (t) async {
      await open(t, Popup.start, size: const Size(1280, 800));
      expect(t.takeException(), isNull);
      final pane = panes.singleWhere((p) => p.id == PaneId.start);
      expect(pane.rect.y + pane.rect.h, lessThanOrEqualTo(800));
      await done(t);
    });

    testWidgets('the keyboard alone moves and opens', (t) async {
      Future<Object> after(List<LogicalKeyboardKey> keys) async {
        asked.clear();
        await open(t, Popup.start);
        for (final k in keys) {
          await press(t, k);
        }
        await press(t, LogicalKeyboardKey.enter);
        await done(t);
        return asked.single;
      }

      const down = LogicalKeyboardKey.arrowDown, right = LogicalKeyboardKey.arrowRight, up = LogicalKeyboardKey.arrowUp;
      expect(await after([down]), 'org.forgeos.ingot');
      expect(await after([down, right, right]), 'org.forgeos.meniscus');
      expect(await after([down, down]), '/home/x/Documents/Budget.ods');
      // Right of the recent files are the places.
      expect(await after([down, down, right]), endsWith('Pictures'));
      // Under the recent files the power buttons; Lock is the first.
      expect(await after([down, down, down]), const bridge.Request.lock());
      // Tab goes through everything: All apps, then the first pin.
      expect(await after([LogicalKeyboardKey.tab, LogicalKeyboardKey.tab, LogicalKeyboardKey.tab]), 'org.forgeos.prospector');
      // All apps is above the pins and opens the launcher.
      await open(t, Popup.start);
      await press(t, down);
      await press(t, up);
      await press(t, LogicalKeyboardKey.enter);
      expect(s.popup, Popup.apps);
      await done(t);
    });

    testWidgets('Restart and Shut down ask once, in place', (t) async {
      for (final (label, action) in [('Restart', bridge.PowerAction.reboot), ('Shut down', bridge.PowerAction.shutdown)]) {
        asked.clear();
        await open(t, Popup.start);
        await t.tap(menuText(label));
        await frames(t);
        expect(requests(), isEmpty);
        expect(s.popup, Popup.start);
        await t.tap(menuText('$label?'));
        await frames(t);
        expect(requests(), [bridge.Request.power(action: action)]);
        expect(s.popup, Popup.none);
        await done(t);
      }
    });

    testWidgets('Escape takes back the question, then closes', (t) async {
      await open(t, Popup.start);
      await t.tap(menuText('Restart'));
      await frames(t);
      await press(t, LogicalKeyboardKey.escape);
      expect(menuText('Restart?'), findsNothing);
      expect(s.popup, Popup.start);
      await press(t, LogicalKeyboardKey.escape);
      expect(s.popup, Popup.none);
      expect(requests(), isEmpty);
      await done(t);
    });

    testWidgets('looking elsewhere withdraws the question; Sleep acts at once', (t) async {
      await open(t, Popup.start);
      await t.tap(menuText('Shut down'));
      await frames(t);
      await press(t, LogicalKeyboardKey.arrowLeft);
      expect(menuText('Shut down?'), findsNothing);
      await t.tap(menuText('Sleep'));
      expect(requests(), [const bridge.Request.power(action: bridge.PowerAction.suspend)]);
      await done(t);
    });

    testWidgets('a right click pins and unpins, and it is kept', (t) async {
      await open(t, Popup.start);
      await t.tap(menuText('Etch'), buttons: kSecondaryButton);
      await frames(t);
      await t.tap(find.text('Unpin from start menu'));
      await frames(t);
      expect(menuText('Etch'), findsNothing);
      expect(loadStartPins(s.startPinsFile), ['org.forgeos.ingot', 'org.forgeos.prospector', 'org.forgeos.meniscus', 'org.forgeos.firebrand']);
      s.startPin('org.example.paint', true);
      s.loadPins();
      expect(s.startApps().last.name, 'Paint');
      await done(t);
    });

    testWidgets('the Menu key opens the same menu', (t) async {
      await open(t, Popup.start);
      await press(t, LogicalKeyboardKey.arrowDown);
      await press(t, LogicalKeyboardKey.contextMenu);
      expect(find.text('Unpin from start menu'), findsOneWidget);
      await press(t, LogicalKeyboardKey.enter);
      expect(s.startApps().first.name, 'Prospector');
      await done(t);
    });
  });

  group('the search', () {
    testWidgets('finds Lock by "lock" and "lock screen", and Enter locks', (t) async {
      for (final words in ['lock', 'Lock screen']) {
        asked.clear();
        s.popup = Popup.launcher;
        await t.pumpWidget(host(const Center(child: Launcher())));
        await frames(t);
        await t.enterText(find.byType(EditableText), words);
        await t.pump();
        expect(find.text('Lock the screen'), findsOneWidget, reason: words);
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pump();
        expect(requests(), [const bridge.Request.lock()], reason: words);
        expect(s.popup, Popup.none);
        await done(t);
      }
    });
  });

  group('the app launcher', () {
    testWidgets('lists every app, on a veil under the search box', (t) async {
      await open(t, Popup.apps);
      for (final a in installed) {
        expect(appCell(a.id), findsOneWidget, reason: a.name);
      }
      expect(panes.map((p) => p.id), [PaneId.apps, PaneId.appsSearch]);
      expect((panes[0].rect.w, panes[0].rect.h, panes[0].radius), (1920, 1080, 0));
      expect((panes[1].rect.x, panes[1].rect.y, panes[1].rect.w, panes[1].rect.h), (680, 84, 560, 60));
      expect(t.getRect(appCell('org.forgeos.ingot')), const Rect.fromLTWH(309, 252, 186, 178));
      await done(t);
    });

    testWidgets('typing filters, Enter opens the first', (t) async {
      await open(t, Popup.apps);
      await t.enterText(find.byType(EditableText), 'not');
      await frames(t);
      expect(appCell('org.forgeos.etch'), findsOneWidget, reason: 'by what it is');
      expect(appCell('org.forgeos.ingot'), findsNothing);
      await press(t, LogicalKeyboardKey.enter);
      expect(asked, ['org.forgeos.etch']);
      await done(t);
    });

    testWidgets('says so when nothing matches, and starts afresh', (t) async {
      await open(t, Popup.apps);
      await t.enterText(find.byType(EditableText), 'zzzz');
      await frames(t);
      expect(find.text('No app with that name. Bloomery can look for it in the store.'), findsOneWidget);
      s.toggle(Popup.apps);
      await t.pump(const Duration(milliseconds: 20));
      s.toggle(Popup.apps);
      await frames(t);
      expect(appCell('org.forgeos.ingot'), findsOneWidget);
      await done(t);
    });

    testWidgets('kinds by click and by Tab', (t) async {
      await open(t, Popup.apps);
      await t.tap(find.byKey(const ValueKey('kind-Games')));
      await frames(t);
      expect(appCell('org.forgeos.firebrand'), findsOneWidget);
      expect(appCell('org.example.chess'), findsOneWidget);
      expect(appCell('org.forgeos.ingot'), findsNothing);
      // Games, then System.
      await press(t, LogicalKeyboardKey.tab);
      expect(appCell('org.forgeos.ingot'), findsOneWidget);
      expect(appCell('org.example.chess'), findsNothing);
      await done(t);
    });

    testWidgets('arrows move across and down the grid', (t) async {
      await open(t, Popup.apps);
      for (final k in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowDown]) {
        await press(t, k);
      }
      await press(t, LogicalKeyboardKey.enter);
      // The first key shows the highlight on the first, then one right, one row.
      expect(asked, [catalogue(installed)[8].id]);
      await done(t);
    });

    testWidgets('a long list scrolls to what is chosen', (t) async {
      await open(t, Popup.apps, size: const Size(1280, 800));
      expect(t.takeException(), isNull);
      for (var i = 0; i < 8; i++) {
        await press(t, LogicalKeyboardKey.arrowDown);
      }
      expect(t.getRect(appCell(catalogue(installed).last.id)).bottom, lessThanOrEqualTo(800));
      await done(t);
    });

    testWidgets('the highlight glides, and jumps with reduced motion', (t) async {
      for (final reduced in [false, true]) {
        await open(t, Popup.apps, reduced: reduced);
        final glide = t.widget<Glide>(find.byKey(const ValueKey('apps-highlight')));
        expect(glide.duration, reduced ? Duration.zero : const Duration(milliseconds: 320));
        await done(t);
      }
    });
  });

  group('kinds', () {
    test('a name or kind comes before a keyword', () {
      final camera = bridge.DesktopApp(
          id: 'c', name: 'Aperture', genericName: '', comment: '', exec: 'true', iconPath: '', keywords: const ['annotate'], categories: const [], terminal: false, wmClass: '');
      expect(filterApps([camera, app('org.forgeos.etch', 'Etch')], 'All', 'not').map((a) => a.name), ['Etch', 'Aperture']);
      // On the stick: setup, not the app that installs packages.
      final setup = [app('org.forgeos.smelter', 'Smelter'), app('org.forgeos.crucible', 'Install Forge OS', generic: 'Setup')];
      expect(filterApps(setup, 'All', 'install').map((a) => a.name), ['Install Forge OS', 'Smelter']);
    });

    test('Forge apps in the design\'s words', () {
      expect(kindOf(app('org.forgeos.smithy', 'Smithy')), ('Code', 'Make'));
      expect(kindOf(app('org.forgeos.weld', 'Weld')), ('Phone', 'Internet'));
    });

    test('others from their categories', () {
      expect(kindOf(app('a', 'A', categories: ['Network', 'WebBrowser'])), ('Web', 'Internet'));
      expect(kindOf(app('a', 'A', categories: ['Game', 'ArcadeGame'])), ('Game', 'Games'));
      expect(kindOf(app('a', 'A', categories: ['Office', 'Spreadsheet'])), ('Sheets', 'Work'));
      expect(kindOf(app('a', 'A', categories: ['Development'], generic: 'Debugger')), ('Debugger', 'Make'));
      expect(kindOf(app('a', 'A')), ('App', 'System'));
    });
  });
}
