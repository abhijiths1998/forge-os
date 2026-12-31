// forge.toml through the real bridge, on a file in a temp folder, and every
// page at two window sizes. Needs the bridge built once:
//   cargo build --release -p forge_bridge   (in de/)
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:temper/main.dart';
import 'package:temper/pages.dart';

final library = '${Directory.current.parent.path}/target/release/libforge_bridge.so';

/// The bridge reads FORGE_CONFIG and the sockets from the process's own
/// environment, which Dart can't set.
void setEnv(String name, String value) {
  final libc = DynamicLibrary.process();
  final malloc = libc.lookupFunction<Pointer<Uint8> Function(IntPtr), Pointer<Uint8> Function(int)>('malloc');
  Pointer<Uint8> c(String s) {
    final units = s.codeUnits;
    final p = malloc(units.length + 1);
    p.asTypedList(units.length + 1)
      ..setAll(0, units)
      ..[units.length] = 0;
    return p;
  }

  libc.lookupFunction<Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Int32), int Function(Pointer<Uint8>, Pointer<Uint8>, int)>('setenv')(c(name), c(value), 1);
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await Future.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue, reason: 'timed out');
}

const afterSave = Duration(milliseconds: 700);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!File(library).existsSync()) {
    test('the settings bridge', () {}, skip: 'not built: $library');
    return;
  }
  late Directory dir;
  late File toml;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('temper_test_');
    // Before the bridge loads: never the user's config or running desktop.
    setEnv('FORGE_CONFIG', '${dir.path}/forge/forge.toml');
    setEnv('FORGE_SOCK', '${dir.path}/none.sock');
    setEnv('FORGE_DAEMON_SOCK', '${dir.path}/none-daemon.sock');
    // Nor the session's permission broker (the Permissions page).
    setEnv('XDG_RUNTIME_DIR', dir.path);
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    expect(configPath(), startsWith(dir.path), reason: 'would write the real config');
    toml = File(configPath());
  });
  tearDownAll(() => dir.deleteSync(recursive: true));
  setUp(() {
    if (toml.parent.existsSync()) toml.parent.deleteSync(recursive: true);
    toml.parent.createSync();
  });

  Future<SettingsModel> open([String? text]) async {
    if (text != null) toml.writeAsStringSync(text);
    final m = SettingsModel();
    addTearDown(m.dispose);
    await m.loadFile();
    return m;
  }

  test('the glass shown is the one drawn', () {
    final file = File('${dir.path}/tier.json')..writeAsStringSync('{"tier":2,"chosen_by":"setup","look":"frosted"}');
    expect(glassLook('', true, tierFile: file.path), 'frosted');
    expect(glassLook('liquid', true, tierFile: file.path), 'liquid');
    expect(glassLook('', false, tierFile: file.path), 'plain');
    file.writeAsStringSync('{"tier":1,"chosen_by":"update"}');
    expect(glassLook('', true, tierFile: file.path), 'liquid');
    expect(glassLook('', true, tierFile: '${dir.path}/none'), 'liquid');
  });

  testWidgets('system sounds: each has a switch, and a change is saved', (tester) async {
    final m = (await tester.runAsync(() => open('[sounds]\noff = ["lock", "kept-as-it-is"]\n')))!;
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: m.palette.materialTheme(), home: Scaffold(body: ListenableBuilder(listenable: m, builder: (_, _) => SingleChildScrollView(child: SoundPage(m: m))))));
    expect(m.config.sounds.volume, 70);
    for (final id in systemSounds.keys) {
      expect(find.byKey(ValueKey('sound-$id')), findsOneWidget);
    }
    // The save starts on a timer of the test's clock, and each of its steps
    // needs the real one and then the test's again.
    Future<void> saved() async {
      await tester.pump(afterSave);
      for (var i = 0; i < 300 && !m.saved; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(m.saved, isTrue);
    }

    Finder switchOf(String id) => find.descendant(of: find.byKey(ValueKey('sound-$id')), matching: find.byType(Switch));
    expect(tester.widget<Switch>(switchOf('lock')).value, isFalse);
    expect(tester.widget<Switch>(switchOf('volume')).value, isTrue);
    await tester.tap(switchOf('volume'));
    await tester.tap(switchOf('lock'));
    await saved();
    expect(toml.readAsStringSync(), contains('off = ["kept-as-it-is", "volume"]'));
    await tester.tap(find.widgetWithText(SwitchListTile, 'System sounds'));
    await tester.pump();
    expect(find.byKey(const ValueKey('sound-volume')), findsNothing);
    await saved();
    expect(toml.readAsStringSync(), contains('enabled = false'));
  });

  group('forge.toml', () {
    test('a change is saved and the rest of the file\'s values are kept', () async {
      final m = await open('autostart = ["mine --flag"]\n[keybinds]\n"Super+Z" = "spawn zed"\n[panel]\nstyle = "pills"\n');
      m.config.general.focusFollowsMouse = true;
      m.changed();
      await until(() => m.saved);
      final text = toml.readAsStringSync();
      expect(text, contains('focus_follows_mouse = true'));
      expect(text, contains('"mine --flag"'));
      expect(text, contains('"Super+Z" = "spawn zed"'));
      expect(text, contains('style = "pills"'));
    });

    test('a broken file is left as it is until the user says to replace it', () async {
      const mine = '# my setup\n[panel\nstyle = "pills"\n';
      final m = await open(mine);
      expect(m.loadError, isNotNull);
      m.config.general.focusFollowsMouse = true;
      m.changed();
      await Future.delayed(afterSave);
      expect(toml.readAsStringSync(), mine);
      await m.save();
      expect(m.loadError, isNull);
      expect(toml.readAsStringSync(), contains('focus_follows_mouse = true'));
    });

    test('overwriting a broken file keeps it, numbered, and a link stays', () async {
      const mine = '# my setup\n[panel\n';
      final real = File('${dir.path}/dotfiles.toml')..writeAsStringSync(mine);
      addTearDown(real.deleteSync);
      Link(toml.path).createSync(real.path);
      File('${toml.path}.broken').writeAsStringSync('older');
      final m = await open();
      expect(m.loadError, isNotNull);
      await m.save();
      expect(m.loadError, isNull);
      expect(File('${toml.path}.broken').readAsStringSync(), 'older');
      expect(File('${toml.path}.broken.1').readAsStringSync(), mine);
      expect(FileSystemEntity.typeSync(toml.path, followLinks: false), FileSystemEntityType.link);
      expect(real.readAsStringSync(), allOf(contains('[panel]'), isNot(contains('my setup'))));
    });

    test('no copy, no change', () async {
      const mine = '[panel\n';
      final m = await open(mine);
      Process.runSync('chmod', ['500', toml.parent.path]);
      addTearDown(() => Process.runSync('chmod', ['700', toml.parent.path]));
      await m.save();
      expect(toml.readAsStringSync(), mine);
      expect(m.loadError, contains('nothing was changed'));
      m.config.general.focusFollowsMouse = true;
      await m.resetAll();
      expect(toml.readAsStringSync(), mine);
      expect(m.config.general.focusFollowsMouse, isTrue);
    });

    test('Reset on a broken file keeps a copy and writes the defaults', () async {
      const mine = '[panel\n';
      final m = await open(mine);
      await m.resetAll();
      await until(() => m.saved && toml.readAsStringSync() != mine);
      expect(File('${toml.path}.broken').readAsStringSync(), mine);
      expect(m.loadError, isNull);
    });

    test('a hand edit made while a change waits is kept and shown', () async {
      final m = await open('[panel]\nstyle = "pills"\n');
      m.config.general.hotCorner = true;
      m.changed();
      toml.writeAsStringSync('[panel]\nstyle = "minimal"\n');
      await until(() => m.saved && m.config.panel.style == 'minimal');
      expect(toml.readAsStringSync(), contains('style = "minimal"'));
      expect(toml.readAsStringSync(), contains('hot_corner = true'));
      expect(m.config.general.hotCorner, isTrue);
    });

    test('a broken file fixed by hand is picked up', () async {
      final m = await open('[panel\n');
      m.changed();
      toml.writeAsStringSync('[panel]\nstyle = "islands"\n');
      await until(() => m.loadError == null && m.config.panel.style == 'islands');
    });

    test('an edit by hand while the window is open is not written over', () async {
      final m = await open('[panel]\nstyle = "pills"\n');
      toml.writeAsStringSync('[panel]\nstyle = "minimal"\n');
      await until(() => m.config.panel.style == 'minimal');
      m.config.general.hotCorner = true;
      m.changed();
      await until(() => m.saved);
      expect(toml.readAsStringSync(), contains('style = "minimal"'));
      expect(toml.readAsStringSync(), contains('hot_corner = true'));
    });

    test('no file yet: defaults, and the first change creates it', () async {
      final m = await open();
      expect(m.loadError, isNull);
      m.changed();
      await until(() => toml.existsSync() && m.saved);
    });
  });

  group('window', () {
    for (final size in const [Size(800, 560), Size(1040, 700)]) {
      for (final dark in [false, true]) {
        testWidgets('every page fits at ${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final m = (await tester.runAsync(() async {
            final m = SettingsModel();
            await m.loadFile();
            return m;
          }))!;
          m.palette = ForgePalette.of(forgeGlass.copyWith(dark: dark));
          for (final page in pages) {
            await tester.pumpWidget(SettingsApp(key: ValueKey(page.id), model: m, initialPage: page.id));
            await tester.pump(const Duration(milliseconds: 100));
            expect(tester.takeException(), isNull, reason: page.id);
          }
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() async => m.dispose());
        });
      }
    }
  });
}
