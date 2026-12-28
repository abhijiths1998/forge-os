// The panel's workspace minimap: click, drag, overflow.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/minimap_layout.dart';
import 'package:hearth_shell/surfaces/minimap.dart';
import 'package:forge_ui/forge_ui.dart';

import 'toplevel.dart';

void main() {
  late List<String> did;
  setUp(() => did = []);

  Future<void> pump(WidgetTester tester, List<MapWorkspace> workspaces, {double room = 600}) => tester.pumpWidget(MaterialApp(
        home: Material(
          child: Align(
            alignment: Alignment.topLeft,
            child: Minimap(
              workspaces: workspaces,
              style: const StillWater(dark: true, accent: Color(0xFFF4B08F)),
              room: room,
              onSwitch: (w) => did.add('switch $w'),
              onFocus: (w) => did.add('focus $w'),
              onClose: (w) => did.add('close $w'),
              onMove: (w, to) => did.add('move $w to $to'),
            ),
          ),
        ),
      ));

  List<MapWorkspace> map(Map<int, int> counts, {int active = 1}) {
    var id = 0;
    return mapWorkspaces(
      [
        for (final e in counts.entries)
          for (var i = 0; i < e.value; i++) window(++id, workspace: e.key),
      ],
      active,
      (t) => (icon: '', name: t.appId),
    );
  }

  testWidgets('a waiting window is marked, said, pulses once and is then still', (tester) async {
    final semantics = tester.ensureSemantics();
    List<MapWorkspace> one(bool waiting) => mapWorkspaces([window(1), window(2, app: 'Notes', workspace: 2, attention: waiting)], 1, (t) => (icon: '', name: t.appId));
    await pump(tester, one(true));
    expect(find.byKey(const ValueKey('waiting')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Notes is waiting')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.tap(find.byKey(const ValueKey('waiting')), warnIfMissed: false);
    expect(did, ['focus 2']);
    await pump(tester, one(false));
    expect(find.byKey(const ValueKey('waiting')), findsNothing);
    expect(find.bySemanticsLabel(RegExp('is waiting')), findsNothing);
    semantics.dispose();
  });

  testWidgets('a waiting window that is only counted is still marked', (tester) async {
    final windows = [for (var i = 1; i <= 30; i++) window(i, app: 'Notes', attention: i == 30)];
    await pump(tester, mapWorkspaces(windows, 1, (t) => (icon: '', name: t.appId)), room: 220);
    expect(find.byKey(const ValueKey('waiting')), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('a click goes to a workspace, a window or a new one', (tester) async {
    await pump(tester, map({1: 1, 3: 1}));
    await tester.tapAt(tester.getTopLeft(find.byKey(const ValueKey('ws-3'))) + const Offset(2, 13));
    await tester.tap(find.byKey(const ValueKey('win-1')));
    await tester.tap(find.byKey(const ValueKey('ws-plus')));
    await tester.tap(find.byKey(const ValueKey('win-2')), buttons: kTertiaryButton);
    expect(did, ['switch 3', 'focus 1', 'switch 2', 'close 2']);
  });

  testWidgets('dragging an icon moves its window; letting go elsewhere does not', (tester) async {
    await pump(tester, map({1: 2, 3: 1}));
    Future<void> drag(Offset to) async {
      final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('win-1'))));
      await g.moveBy(const Offset(20, 0));
      await g.moveTo(to);
      await tester.pump();
      await g.up();
      await tester.pump();
    }

    await drag(tester.getCenter(find.byKey(const ValueKey('ws-3'))));
    await drag(tester.getCenter(find.byKey(const ValueKey('ws-plus'))));
    // Onto its own workspace, and onto nothing: cancelled.
    await drag(tester.getCenter(find.byKey(const ValueKey('ws-1'))));
    await drag(const Offset(300, 300));
    expect(did, ['move 1 to 3', 'move 1 to 2']);
  });

  testWidgets('many windows are counted and stay inside their room', (tester) async {
    const room = 260.0;
    final full = map({for (var i = 1; i <= 10; i++) i: 4});
    await pump(tester, map({1: 9}), room: room);
    expect(find.text('+5'), findsOneWidget);
    expect(tester.getSize(find.byType(Minimap)).width, lessThanOrEqualTo(room));
    await pump(tester, full, room: room);
    expect(tester.getSize(find.byType(Minimap)).width, lessThanOrEqualTo(room));
    expect(tester.takeException(), isNull);
  });

  test('the cap falls as room runs out', () {
    expect(minimapCap([6], 600), 4);
    // Three of six need 293 px with two icons each, 221 with one.
    expect(minimapCap([6, 6, 6], 300), 2);
    expect(minimapCap([6, 6, 6], 260), 1);
    expect(minimapCap([for (var i = 0; i < 10; i++) 4], 200), 0);
    expect(minimapWidth([2], 4), 12 + 40 + 4 + minimapGap + minimapPlus);
  });

  test('a new workspace is the first empty one', () {
    expect(nextWorkspace({1, 3}, 1), 2);
    expect(nextWorkspace({1}, 2), 3);
    expect(nextWorkspace({for (var i = 1; i <= 10; i++) i}, 1), null);
  });
}
