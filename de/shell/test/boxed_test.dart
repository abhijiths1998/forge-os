// A window from a box is its box's app, whatever it calls itself.
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:hearth_shell/services/dock_model.dart';
import 'package:hearth_shell/services/shell_state.dart';

import 'toplevel.dart';

void main() {
  final s = ShellState.instance;
  setUp(() => s.apps = [desktop('org.forgeos.prospector'), desktop('org.example.notes'), desktop('game')]);
  List<DockEntry> dock(List<Toplevel> windows) => dockEntries(['org.forgeos.prospector'], s.apps, windows, s.appFor);

  test('a box that claims a pinned app does not land on its icon', () {
    for (final claim in ['org.forgeos.prospector', 'prospector', 'x.prospector']) {
      final windows = [window(1, app: claim, boxed: 'org.example.notes'), window(2, app: claim, boxed: '')];
      expect(s.appFor(windows[0])?.id, 'org.example.notes');
      expect(s.appFor(windows[1]), isNull);
      final entries = dock(windows);
      expect(entries.first.id, 'org.forgeos.prospector');
      expect(entries.first.windows, isEmpty);
      expect([for (final e in entries.skip(1)) e.name], ['org.example.notes', 'Unknown app']);
      expect(entries.last.icon, unknownIcon);
      expect(entries.last.app, isNull, reason: 'no New window, no Pin');
    }
  });

  test('a box with no desktop entry is nobody: not its title, not its app_id', () {
    final t = window(3, app: 'game', boxed: 'file.game.h0123456789abcdef');
    expect(s.appFor(t), isNull);
    expect(windowName(t, null), unknownName);
    expect(windowIcon(t, null), unknownIcon);
    // Two of them are one place; two boxes that name no app are two.
    expect(dock([t, window(4, app: 'b', boxed: t.boxed)]).length, 2);
    expect(dock([window(5, boxed: ''), window(6, boxed: '')]).length, 3);
  });

  test('a box of an app whose file name is no app id is found', () {
    expect(s.appFor(window(1, app: 'zzz', boxed: 'app.local.game'))?.id, 'game');
    expect(boxedApp([desktop('2 Fast')], 'app.local._2_Fast')?.id, '2 Fast');
    expect(boxedApp([desktop('org.a.b')], 'app.local.org_a_b'), isNull);
  });

  test('a window from outside a box is matched as before', () {
    expect(dock([window(1, app: 'prospector')]).single.windows.single.id, 1);
  });

  test('a notification from a boxed file does not borrow an app by name', () {
    DesktopApp iconed(String id, String name) => DesktopApp(id: id, name: name, genericName: '', comment: '', exec: id, iconPath: '/i/$id.svg', keywords: const [], categories: const [], terminal: false, wmClass: '');
    final apps = [iconed('org.mozilla.firefox', 'Firefox'), iconed('smelter-ledger', 'Ledger')];
    String icon(String appIcon, String name) => notificationIcon(apps, appIcon, name, null);
    for (final id in ['file.Firefox.h0123456789abcdef', 'unpacked.firefox.h0123456789abcdef', 'org.evil.firefox']) {
      expect(icon(id, 'Firefox'), unknownIcon, reason: id);
    }
    expect(icon('', unknownName), unknownIcon);
    expect(icon('', 'Firefox'), '/i/org.mozilla.firefox.svg', reason: 'the user\'s own, by name');
    expect(icon('unpacked.ledger.h0123456789abcdef', 'x'), '/i/smelter-ledger.svg');
    expect(boxedApp(apps, 'unpacked.ledger.h0123456789abcdef')?.name, 'Ledger');
  });
}
