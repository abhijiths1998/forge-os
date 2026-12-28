// The Permissions page against the real Touchstone broker (a private one, on
// a socket in a temp folder, trusting this test as Temper). Needs, in de/:
//   cargo build --release -p forge_bridge --lib --examples
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:temper/main.dart';

import 'settings_test.dart' show setEnv;

final release = '${Directory.current.parent.path}/target/release';
const reel = 'file.Reel_AppImage.h0123456789abcdef';
const huddle = 'org.example.huddle';
const ledger = 'unpacked.ledger.h0123456789abcdef';

void entry(Directory dir, String stem, String name, String exec, [String extra = '']) {
  File('${dir.path}/share/applications/$stem.desktop')
    ..createSync(recursive: true)
    ..writeAsStringSync('[Desktop Entry]\nType=Application\nName=$name\nExec=$exec\n$extra');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final broker = '$release/examples/temper_broker';
  if (!File(broker).existsSync() || !File('$release/libforge_bridge.so').existsSync()) {
    test('permissions', () {}, skip: 'not built: $broker');
    return;
  }

  late Directory dir;
  Process? running;

  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('$release/libforge_bridge.so')));
  setUp(() {
    // Short: a socket's path has little room.
    dir = Directory.systemTemp.createTempSync('p');
    // Never the session's own broker, apps or files.
    for (final (name, sub) in const [('HOME', 'home'), ('XDG_RUNTIME_DIR', 'run'), ('XDG_DATA_HOME', 'data'), ('XDG_DATA_DIRS', 'share'), ('XDG_STATE_HOME', 'state'), ('XDG_CONFIG_HOME', 'config')]) {
      Directory('${dir.path}/$sub').createSync();
      setEnv(name, '${dir.path}/$sub');
    }
    setEnv('FORGE_CONFIG', '${dir.path}/forge.toml');
    setEnv('FORGE_SOCK', '${dir.path}/none');
    setEnv('FORGE_DAEMON_SOCK', '${dir.path}/none');
    entry(dir, huddle, 'Huddle', 'touchstone run $huddle', 'X-Diecast=1\n');
    entry(dir, 'org.example.darkroom', 'Darkroom', 'touchstone run org.example.darkroom', 'X-Diecast=1\n');
    entry(dir, 'org.example.pastebuddy', 'PasteBuddy', 'touchstone run org.example.pastebuddy', 'X-Smelter=1\n');
    entry(dir, 'org.example.draw', 'Draw', 'flatpak run org.example.draw', 'X-Flatpak=org.example.draw\n');
    entry(dir, 'org.example.terminal', 'Terminal', 'meniscus');
    entry(dir, ledger, 'Ledger', 'touchstone run $ledger', 'X-Smelter=1\n');
  });
  tearDown(() {
    running?.kill();
    running = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> start([List<String> more = const ['seed']]) async {
    final p = await Process.start(broker, ['${dir.path}/run', Platform.resolvedExecutable, ...more, 'until-eof']);
    running = p;
    await p.stdout.transform(utf8.decoder).firstWhere((s) => s.contains('ready'));
  }

  /// Let the bridge's answers (real time) reach the widgets (test time).
  Future<void> wait(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue, reason: 'timed out');
    await tester.pumpAndSettle();
  }

  Future<SettingsModel> open(WidgetTester tester, {Size size = const Size(1040, 700), bool dark = true, List<String>? broker = const ['seed']}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final m = (await tester.runAsync(() async {
      if (broker != null) await start(broker);
      final m = SettingsModel();
      await m.loadFile();
      return m;
    }))!;
    m.palette = ForgePalette.of(forgeGlass.copyWith(dark: dark));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      m.dispose();
    });
    await tester.pumpWidget(SettingsApp(model: m, initialPage: 'permissions'));
    await wait(tester, () => m.permissions.running != null);
    return m;
  }

  AdminApp app(SettingsModel m, String id) => m.permissions.apps.singleWhere((a) => a.id == id);

  Future<void> choose(WidgetTester tester, String row, String value) async {
    await tester.ensureVisible(find.byKey(ValueKey('pick-$row')));
    await tester.tap(find.byKey(ValueKey('pick-$row')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(value).last);
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, SettingsModel m, String name) async {
    await tester.tap(find.widgetWithText(ListTile, name));
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets('without a broker it says so, and fills in when one starts', (tester) async {
    final m = await open(tester, broker: null);
    expect(find.text('Touchstone isn\'t running'), findsOneWidget);
    // Nothing is pressed and nothing polls: the socket appearing is enough.
    await tester.runAsync(() => start());
    await wait(tester, () => m.permissions.running == true);
    expect(find.widgetWithText(ListTile, 'Huddle'), findsOneWidget);
    await tester.runAsync(() async {
      running!.kill();
      await running!.exitCode;
    });
    await wait(tester, () => m.permissions.running == false);
    expect(find.text('Touchstone isn\'t running'), findsOneWidget);
  });

  testWidgets('contained apps have controls; full access ones have none', (tester) async {
    final m = await open(tester);
    expect(app(m, 'org.example.terminal').full, isTrue);
    expect(app(m, huddle).full, isFalse);
    expect(app(m, reel).full, isFalse);
    expect(app(m, 'org.example.draw').flatpak, isTrue);

    await select(tester, m, 'Terminal');
    expect(find.text('Touchstone can\'t limit this app'), findsOneWidget);
    expect(find.byType(DropdownButton<AdminSetting>), findsNothing);
    expect(find.byType(DropdownButton<bool>), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Take everything back'), findsNothing);
    expect(find.text('Contain this app'), findsNothing);

    await select(tester, m, 'Draw');
    expect(find.text('Contained by Flatpak'), findsOneWidget);
    // Its files and internet are Flatpak's: nothing here pretends otherwise.
    expect(find.text('Internet'), findsNothing);
    expect(find.text('Add folder'), findsNothing);
    expect(find.text('Advanced'), findsNothing);
  });

  testWidgets('camera, screen and internet: what is chosen is what the broker holds', (tester) async {
    final m = await open(tester, broker: ['seed', 'running:$huddle']);
    await select(tester, m, 'Huddle');
    expect(app(m, huddle).running, isTrue);

    // The screen is never given for good.
    await tester.tap(find.byKey(const ValueKey('pick-See the screen')));
    await tester.pumpAndSettle();
    expect(find.text('Never'), findsWidgets);
    expect(find.text('Always'), findsNWidgets(2), reason: 'only camera and microphone, which show it already');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // The portal for it is closed to boxes: nothing to choose.
    expect(find.text('Location'), findsOneWidget);
    expect(find.byKey(const ValueKey('pick-Location')), findsNothing);

    await choose(tester, 'Camera', 'Never');
    await wait(tester, () => app(m, huddle).camera == AdminSetting.never);
    expect(find.text('Changed. It is true now.'), findsOneWidget);

    await choose(tester, 'Internet', 'Blocked');
    await wait(tester, () => !app(m, huddle).network);
    expect(find.text('Not finished yet. Close and reopen Huddle to finish.'), findsOneWidget);
    // A later change that holds at once doesn't hide that one.
    await choose(tester, 'Microphone', 'Never');
    await wait(tester, () => app(m, huddle).microphone == AdminSetting.never);
    expect(find.text('Not finished yet. Close and reopen Huddle to finish.'), findsOneWidget);
  });

  testWidgets('an app that isn\'t running is told the change holds, too', (tester) async {
    final m = await open(tester);
    await select(tester, m, 'Huddle');
    await choose(tester, 'Camera', 'Never');
    await wait(tester, () => app(m, huddle).camera == AdminSetting.never);
    expect(find.text('Changed. It is true now.'), findsOneWidget);
  });

  testWidgets('folders are added and removed one by one', (tester) async {
    final m = await open(tester);
    await select(tester, m, 'Darkroom');
    expect(app(m, 'org.example.darkroom').folders, ['pictures']);
    await press(tester, find.text('Add folder'));
    expect(find.widgetWithText(MenuItemButton, 'Pictures'), findsNothing);
    await tester.tap(find.widgetWithText(MenuItemButton, 'Music'));
    await tester.pumpAndSettle();
    await wait(tester, () => app(m, 'org.example.darkroom').folders.length == 2);
    await press(tester, find.byTooltip('Remove Pictures'));
    await wait(tester, () => app(m, 'org.example.darkroom').folders.join() == 'music');
  });

  testWidgets('take everything back', (tester) async {
    final m = await open(tester);
    await select(tester, m, 'Huddle');
    await press(tester, find.text('Take everything back'));
    await tester.tap(find.text('Take back'));
    await tester.pumpAndSettle();
    await wait(tester, () => app(m, huddle).camera == AdminSetting.never);
    final a = app(m, huddle);
    expect([a.microphone, a.screen, a.location], everyElement(AdminSetting.never));
    expect(a.network || a.notifications, isFalse);
    expect(a.folders, isEmpty);
  });

  testWidgets('full access: the password only where the broker wants it, and never left behind', (tester) async {
    final m = await open(tester);
    await select(tester, m, 'PasteBuddy');
    expect(app(m, 'org.example.pastebuddy').needsPassword, isTrue);
    expect(find.text('Runs outside the box, as you. Needs your password.'), findsOneWidget);
    await press(tester, find.text('Give full access…'));
    expect(find.text('PasteBuddy could do anything you can'), findsOneWidget);
    expect(find.textContaining('see passwords you copy'), findsOneWidget);
    expect(find.textContaining('administrator password'), findsNothing, reason: 'not unpacked');
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field.last).obscureText, isTrue);
    await tester.enterText(field.last, 'wrong');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await wait(tester, () => find.text('That password isn\'t right.').evaluate().isNotEmpty);
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
    expect(app(m, 'org.example.pastebuddy').full, isFalse);
    await tester.enterText(find.byType(TextField).last, 'hunter2');
    await tester.tap(find.text('Give full access'));
    await wait(tester, () => app(m, 'org.example.pastebuddy').full);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('hunter2'), findsNothing);
    // Back into a box: no password.
    await press(tester, find.text('Contain this app'));
    await wait(tester, () => !app(m, 'org.example.pastebuddy').full);

    // An installed package: asked to confirm, not for a password.
    await select(tester, m, 'Huddle');
    expect(find.text('Runs outside the box, as you.'), findsOneWidget);
    await press(tester, find.text('Give full access…'));
    expect(find.text('Your password'), findsNothing);
    await tester.tap(find.text('Give full access'));
    await wait(tester, () => app(m, huddle).full);
  });

  testWidgets('an unpacked package is said to have no administrator rights', (tester) async {
    final m = await open(tester);
    await select(tester, m, 'Ledger');
    await press(tester, find.text('Give full access…'));
    expect(find.textContaining('Anything in it that asks for the administrator password will not work.'), findsOneWidget);
  });

  testWidgets('forgetting an app takes its record and nothing else', (tester) async {
    const darkroom = 'org.example.darkroom';
    final m = await open(tester);
    await select(tester, m, 'Darkroom');
    final log = m.permissions.activity.where((e) => e.app == darkroom).length;
    expect(app(m, darkroom).folders, ['pictures']);
    expect(find.text('It will ask again next time, and its files stay.'), findsOneWidget);
    await press(tester, find.text('Forget'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(app(m, darkroom).folders, ['pictures']);
    await press(tester, find.text('Forget'));
    await tester.tap(find.widgetWithText(FilledButton, 'Forget').last);
    await wait(tester, () => app(m, darkroom).folders.isEmpty);
    // Nothing is given for having been forgotten, and the log is kept.
    expect(app(m, darkroom).needsPassword, isTrue);
    expect(m.permissions.activity.where((e) => e.app == darkroom).length, log);
    expect(m.permissions.error, isNull);
  });

  testWidgets('an app that runs can\'t be forgotten', (tester) async {
    final m = await open(tester, broker: ['seed', 'running:$huddle']);
    await select(tester, m, 'Huddle');
    expect(find.text('Close Huddle first'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Forget')).onPressed, isNull);
  });

  testWidgets('X11 and user namespaces take the password where full access would', (tester) async {
    // Darkroom's record says nothing of a package: its origin isn't known.
    const darkroom = 'org.example.darkroom';
    final m = await open(tester, broker: ['seed']);
    await select(tester, m, 'Darkroom');
    expect(app(m, darkroom).needsPassword, isTrue);
    await press(tester, find.text('Advanced'));
    // The graphics card is no weakening that is asked for.
    await press(tester, find.text('Graphics card'));
    await wait(tester, () => !app(m, darkroom).gpu);
    expect(find.text('Your password'), findsNothing);
    await press(tester, find.text('X11 windows'));
    await tester.enterText(find.byType(TextField).last, 'nope');
    await tester.tap(find.text('Turn on'));
    await wait(tester, () => find.text('That password isn\'t right.').evaluate().isNotEmpty);
    expect(app(m, darkroom).x11, isFalse);
    await tester.enterText(find.byType(TextField).last, 'hunter2');
    await tester.tap(find.text('Turn on'));
    await wait(tester, () => app(m, darkroom).x11);
    await tester.pumpAndSettle();
    expect(find.text('hunter2'), findsNothing);
    expect(find.text('Turn on'), findsNothing);
    // Turning it off again asks nothing.
    await press(tester, find.text('X11 windows'));
    await wait(tester, () => !app(m, darkroom).x11);
    expect(find.text('Your password'), findsNothing);
  });

  testWidgets('advanced names each risk', (tester) async {
    final m = await open(tester);
    await select(tester, m, 'Huddle');
    await press(tester, find.text('Advanced'));
    expect(find.text('X11 has no walls between apps. This app could see your other X11 apps, read what you type there, type and click in them, and read the clipboard while you use one. With an X11 terminal open, it could run commands as you. It can also come to the front and look like another app.'), findsOneWidget);
    await press(tester, find.text('X11 windows'));
    await wait(tester, () => app(m, huddle).x11);
    expect(app(m, huddle).userns, isFalse);
    expect(app(m, huddle).gpu, isTrue);
  });

  testWidgets('activity is by day, with blocked attempts marked', (tester) async {
    final m = await open(tester);
    await tester.tap(find.text('Activity'));
    await wait(tester, () => m.permissions.activity.isNotEmpty);
    expect(find.text('Who used what'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Used for 14 min'), findsNWidgets(2));
    expect(find.text('Blocked'), findsWidgets);
    expect(find.byIcon(Icons.block_rounded), findsWidgets);
    await tester.scrollUntilVisible(find.text('Yesterday'), 100, scrollable: find.byType(Scrollable).last);
  });

  testWidgets('a broken store: a banner, nothing to change, and Start over', (tester) async {
    final m = await open(tester, broker: ['broken']);
    expect(find.textContaining('can\'t be read'), findsOneWidget);
    // Nothing is shown as allowed that no box would get.
    expect(app(m, huddle).network || app(m, huddle).notifications, isFalse);
    await select(tester, m, 'Huddle');
    final pick = tester.widget<DropdownButton<AdminSetting>>(find.byKey(const ValueKey('pick-Camera')));
    expect(pick.onChanged, isNull);
    await tester.tap(find.text('Start over'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Start over'));
    await wait(tester, () => m.permissions.storeBroken == null);
    expect(find.textContaining('can\'t be read'), findsNothing);
  });

  testWidgets('the keyboard alone reaches an app and changes it', (tester) async {
    final m = await open(tester);
    Future<void> tabTo(bool Function(BuildContext) there) async {
      for (var i = 0; i < 80; i++) {
        final at = FocusManager.instance.primaryFocus?.context;
        if (at != null && there(at)) return;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      fail('not reachable with Tab');
    }

    bool inside(BuildContext at, Finder f) => find.descendant(of: f, matching: find.byWidget(at.widget)).evaluate().isNotEmpty;
    await tabTo((c) => inside(c, find.widgetWithText(ListTile, 'PasteBuddy')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(m.permissions.selected, 'org.example.pastebuddy');
    await tabTo((c) => inside(c, find.byKey(const ValueKey('pick-Camera'))));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await wait(tester, () => app(m, 'org.example.pastebuddy').camera == AdminSetting.always);
  });

  testWidgets('a narrow window shows the list, then the app, then the list', (tester) async {
    for (final dark in [false, true]) {
      final m = await open(tester, size: const Size(800, 560), dark: dark, broker: dark ? null : const ['seed']);
      expect(find.text('All apps'), findsNothing);
      await select(tester, m, 'Huddle');
      expect(find.text('Take everything back'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Darkroom'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('All apps'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Darkroom'), findsOneWidget);
      await tester.tap(find.text('Activity'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
