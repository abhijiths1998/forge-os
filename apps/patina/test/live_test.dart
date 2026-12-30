// The Live page, with the system stood in for.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:patina/engine.dart';
import 'package:patina/live.dart';

const _list = '''
now: off  (30 fps, scale 0.5)
pause: fullscreen=on games=on battery=off low_battery=on battery_below=20 low_power=on
place: auto (the timezone's)
status: this graphics card is too slow for it
  aurora         /usr/share/forge/livewall/aurora.frag
  still-valley   /usr/share/forge/livewall/still-valley.frag
''';

class _Fake extends LiveApi {
  _Fake(this.tierIs);

  final int tierIs;
  final asked = <String>[];
  String now = 'off';

  @override
  Future<LiveState> state() async => LiveState.parse(_list.replaceFirst('now: off', 'now: $now'));
  @override
  Future<String?> set(String source) async {
    asked.add(source);
    now = source;
    return null;
  }

  @override
  Future<String?> settings(Map<String, String> kv) async {
    asked.add(kv.entries.map((e) => '${e.key}=${e.value}').join(' '));
    return null;
  }

  @override
  Future<LivePlace?> place() async => const LivePlace('22.57', '88.37', 'timezone Asia/Kolkata');
  @override
  Future<File?> preview(String shader) async => null;
  @override
  int? tier() => tierIs;
}

void main() {
  test('reads what hearthctl and forge-livewall say', () {
    final s = LiveState.parse(_list);
    expect(s.now, 'off');
    expect(s.shaders, ['aurora', 'still-valley']);
    expect(s.settings['low_battery'], 'on');
    expect(s.settings['fps'], '30');
    expect(s.status, 'this graphics card is too slow for it');
    expect(LiveState.parse('now: /home/a b/c.mp4  (15 fps, scale 0.5)\n').now, '/home/a b/c.mp4');
    final p = LivePlace.parse('place    -33.87, 151.22 (set)\ntime     x\n')!;
    expect((p.lat, p.lon, p.byHand), ('-33.87', '151.22', true));
  });

  Future<_Fake> show(WidgetTester tester, {int tier = 3}) async {
    tester.view.physicalSize = const Size(900, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final palette = ForgePalette.of(forgeGlass);
    final api = _Fake(tier);
    await tester.pumpWidget(MaterialApp(
      theme: palette.materialTheme(),
      home: Scaffold(body: LivePage(palette: palette, api: api)),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('the switch starts Still Valley, and off stops it', (tester) async {
    final api = await show(tester);
    expect(find.textContaining('timezone Asia/Kolkata'), findsOneWidget);
    expect(find.textContaining('modest'), findsNothing);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(api.asked, ['still-valley', 'off']);
    // Nothing is left ticking once it is closed.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a card turns that one on; a modest computer is told', (tester) async {
    final api = await show(tester, tier: 2);
    expect(find.textContaining('tier 2'), findsOneWidget);
    await tester.tap(find.text('Aurora'));
    await tester.pumpAndSettle();
    expect(api.asked, ['aurora']);
    await tester.pumpWidget(const SizedBox());
  });
}
