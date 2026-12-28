// The Focus page, on a forge.toml in a temp folder through the real bridge.
// Needs it built once: cargo build --release -p forge_bridge   (in de/)
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:temper/focus.dart';
import 'package:temper/main.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!File(library).existsSync()) {
    test('the Focus page', () {}, skip: 'not built: $library');
    return;
  }
  late Directory dir;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('temper_focus_');
    // Before the bridge loads: never the user's config or running desktop.
    setEnv('FORGE_CONFIG', '${dir.path}/forge/forge.toml');
    setEnv('FORGE_SOCK', '${dir.path}/none.sock');
    setEnv('FORGE_DAEMON_SOCK', '${dir.path}/none-daemon.sock');
    setEnv('XDG_RUNTIME_DIR', dir.path);
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    expect(configPath(), startsWith(dir.path), reason: 'would write the real config');
    FocusPage.installed = (_) async => [
          const DesktopApp(id: 'discord', name: 'Discord', genericName: '', comment: '', exec: 'true', iconPath: '', keywords: [], categories: [], terminal: false, wmClass: ''),
          const DesktopApp(id: 'org.x.Mail', name: 'Postbox', genericName: '', comment: '', exec: 'true', iconPath: '', keywords: [], categories: [], terminal: false, wmClass: ''),
        ];
  });
  tearDownAll(() => dir.deleteSync(recursive: true));
  setUp(() {
    final forge = Directory('${dir.path}/forge');
    if (forge.existsSync()) forge.deleteSync(recursive: true);
    forge.createSync();
  });

  testWidgets('profiles are shown, changed and saved', (tester) async {
    tester.view.physicalSize = const Size(1040, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final m = (await tester.runAsync(() async {
      final m = SettingsModel();
      await m.loadFile();
      return m;
    }))!;
    await tester.pumpWidget(SettingsApp(model: m, initialPage: 'focus'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Focus is off'), findsOneWidget);
    expect(find.text('Add profile'), findsOneWidget);
    expect(m.config.focusProfiles.map((p) => p.name), ['Deep work', 'Study']);
    // Only installed apps make chips.
    expect(find.widgetWithText(InputChip, 'Discord'), findsNWidgets(2));
    expect(find.byType(InputChip), findsNWidgets(2));

    await tester.tap(find.text('Urgent notifications come through').first);
    await tester.tap(find.widgetWithText(FilterChip, 'Mon').first);
    await tester.pump();
    expect(find.widgetWithText(TextField, '09:00'), findsWidgets);
    await tester.enterText(find.widgetWithText(TextField, '09:00').first, '25:00');
    await tester.pump();
    expect(find.text('A time, like 09:00'), findsOneWidget);
    expect(m.config.focusProfiles.first.start, '09:00', reason: 'nonsense is not kept');
    await tester.enterText(find.widgetWithText(TextField, '25:00').first, '08:30');

    // A name of its own.
    await tester.enterText(find.widgetWithText(TextField, 'Study').first, 'deep work');
    await tester.pump();
    expect(find.text('Another profile has this name'), findsOneWidget);
    await tester.tap(find.text('Add profile'));
    await tester.tap(find.text('Keep a record of time in Focus'));
    await tester.pump();

    final toml = await tester.runAsync(() async {
      await m.save();
      return File(configPath()).readAsStringSync();
    });
    expect(toml, contains('[[focus_profiles]]'));
    expect(toml, contains('name = "New profile"'));
    expect(toml, contains('start = "08:30"'));
    expect(toml, contains('record = false'));
    final again = (await tester.runAsync(loadConfig))!;
    expect(again.focusProfiles.map((p) => p.name), ['Deep work', 'Study', 'New profile']);
    expect(again.focusProfiles.first.allowUrgent, isFalse);
    expect(again.focusProfiles.first.days, ['mon']);

    await tester.tap(find.text('Remove').last);
    await tester.pump();
    expect(m.config.focusProfiles.length, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() async => m.dispose());
  });
}
