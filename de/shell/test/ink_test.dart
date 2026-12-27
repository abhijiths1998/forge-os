// Text straight on the wallpaper: its ink goes by the picture behind it.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;
import 'package:forge_widget_kit/forge_widget_kit.dart';
import 'package:hearth_shell/forge_widgets/data.dart';
import 'package:hearth_shell/forge_widgets/desktop.dart';
import 'package:hearth_shell/forge_widgets/ink.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/services/surfaces.dart';

/// A 1920x1080 screen with a 40 px bar: `top` luminance over `bottom`.
bridge.ScreenBackdrop _screen(int top, int bottom, {int width = 1920, int height = 1080}) => bridge.ScreenBackdrop(
      width: width,
      height: height,
      area: bridge.Rect(x: 0, y: 40, w: width, h: height - 40),
      cols: 64,
      rows: 36,
      luma: Uint8List.fromList([for (var y = 0; y < 36; y++) ...List.filled(64, y < 18 ? top : bottom)]),
    );

const _area = Size(1920, 1040);

void main() {
  // Outside the tests: it replaces ErrorWidget.builder.
  setUpAll(registerWidgets);

  test('the ink is for what is behind the text, not the whole picture', () {
    final screens = [_screen(230, 8)];
    expect(lightInkFor(screens, _area, const Rect.fromLTWH(580, 80, 760, 200)), false);
    expect(lightInkFor(screens, _area, const Rect.fromLTWH(580, 700, 760, 200)), true);
  });

  test('unknown is unknown', () {
    const r = Rect.fromLTWH(580, 80, 760, 200);
    expect(lightInkFor(const [], _area, r), null);
    expect(lightInkFor([_screen(0, 0)], Size.zero, r), null);
    expect(lightInkFor([_screen(0, 0)], _area, const Rect.fromLTWH(4000, 80, 100, 100)), null);
    final broken = _screen(0, 0);
    expect(lightInkFor([bridge.ScreenBackdrop(width: 1920, height: 1080, area: broken.area, cols: 64, rows: 36, luma: Uint8List(3))], _area, r), null);
  });

  test('the screen whose free area is the surface is the one read', () {
    final screens = [_screen(255, 255), _screen(0, 0, width: 1280, height: 720)];
    const r = Rect.fromLTWH(300, 80, 600, 200);
    expect(lightInkFor(screens, _area, r), false);
    expect(lightInkFor(screens, const Size(1280, 680), r), true);
  });

  testWidgets('the desktop clock follows the wallpaper, and only then rebuilds', (t) async {
    final home = Directory.systemTemp.createTempSync('ink-test');
    addTearDown(() => home.deleteSync(recursive: true));
    WidgetPaths.configOverride = '${home.path}/config';
    WidgetPaths.dataOverride = '${home.path}/data';
    t.view.physicalSize = _area;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    WidgetData.instance = ShellWidgetData();
    final store = WidgetsStore.instance;
    store.desktop
      ..clear()
      ..add(WidgetSpec(id: 'c', kind: 'bigclock', x: 0, y: 80, w: 760, h: 200));
    final s = ShellState.instance;
    Color ink() => t.widget<Text>(find.textContaining(':')).style!.color!;
    Future<void> show() async {
      await t.pumpWidget(MaterialApp(home: ListenableBuilder(listenable: surfaceChanges('widgets'), builder: (_, _) => DesktopWidgets())));
      await t.pump();
    }

    var rebuilds = 0;
    void count() => rebuilds++;
    surfaceChanges('widgets').addListener(count);
    addTearDown(() => surfaceChanges('widgets').removeListener(count));

    s.backdrop = [_screen(8, 230)];
    s.notifyListeners();
    await show();
    expect(ink(), const Color(0xFFF3F1F6));
    s.backdrop = [_screen(230, 8)];
    s.notifyListeners();
    await t.pump();
    expect(ink(), const Color(0xFF14302F));
    // Nothing new: nothing to draw.
    final before = rebuilds;
    s.notifyListeners();
    expect(rebuilds, before);
    store.desktop.clear();
    await t.pumpWidget(const SizedBox());
  });
}
