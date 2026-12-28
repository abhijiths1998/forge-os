// What the dock holds and what a click does.

import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/dock_model.dart';

import 'toplevel.dart';

void main() {
  group('a click', () {
    test('launches what is not running', () {
      expect(dockClick([]), isA<LaunchApp>());
    });

    test('focuses the window last used, else the first not minimised', () {
      final windows = [window(1, minimized: true), window(2), window(3)];
      expect((dockClick(windows, lastUsed: 3) as FocusWindow).window, 3);
      expect((dockClick(windows) as FocusWindow).window, 2);
      expect((dockClick(windows, lastUsed: 99) as FocusWindow).window, 2);
    });

    test('brings a minimised app back', () {
      expect((dockClick([window(4, minimized: true)]) as FocusWindow).window, 4);
    });

    test('cycles the focused app\'s windows', () {
      expect((dockClick([window(1, focused: true), window(2)]) as FocusWindow).window, 2);
      expect((dockClick([window(1), window(2, focused: true)]) as FocusWindow).window, 1);
    });

    test('minimises a focused lone window', () {
      expect((dockClick([window(7, focused: true)]) as MinimiseWindow).window, 7);
    });
  });

  test('a waiting window is the one a click brings, even from another workspace', () {
    final windows = [window(1, focused: true), window(2), window(3, workspace: 2, attention: true)];
    expect((dockClick(windows, lastUsed: 2) as FocusWindow).window, 3);
    // Nothing waiting any more: the usual cycle.
    expect((dockClick([window(1, focused: true), window(2)]) as FocusWindow).window, 2);
    final entries = dockEntries([], [desktop('a')], windows, (t) => desktop('a'));
    expect(entries.single.waiting, isTrue);
  });

  test('pinned apps that are installed come first, then what else runs', () {
    final apps = [desktop('files'), desktop('notes'), desktop('game')];
    final entries = dockEntries(
      ['notes', 'gone', 'files'],
      apps,
      [window(2, app: 'game'), window(1, app: 'files'), window(3, app: ''), window(4, app: 'unknown')],
      (t) => apps.where((a) => a.id == t.appId).firstOrNull,
    );
    expect([for (final e in entries) e.id], ['notes', 'files', 'game', 'window-3', 'unknown']);
    expect([for (final e in entries) e.pinned], [true, true, false, false, false]);
    expect(entries[1].windows.single.id, 1);
    // A window with no desktop file is named by its title.
    expect(entries.last.name, 'w4');
  });

  test('defaults pin one installed app for each role', () {
    expect(defaultPinned(['firefox', 'org.forgeos.ingot', 'thunar', 'kitty']), ['org.forgeos.ingot', 'firefox', 'kitty']);
  });

  test('dragging reorders, and pins what was not pinned', () {
    expect(reorder(['a', 'b', 'c'], 'a', 'c'), ['b', 'c', 'a']);
    expect(reorder(['a', 'b', 'c'], 'c', 'a'), ['c', 'a', 'b']);
    expect(reorder(['a', 'b'], 'x', 'b'), ['a', 'x', 'b']);
    expect(reorder(['a', 'b'], 'a', 'a'), ['a', 'b']);
  });
}
