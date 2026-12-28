// What the dock holds and what a click on it does, apart from how it looks.

import 'package:forge_bridge/forge_bridge.dart';

class DockEntry {
  DockEntry({required this.id, required this.app, required this.windows, required this.pinned});

  /// The desktop file id; for a window with no desktop file, its app id.
  final String id;
  final DesktopApp? app;
  final List<Toplevel> windows;
  final bool pinned;

  String get name => app?.name ?? (windows.isEmpty || windows.first.title.isEmpty ? id : windows.first.title);
  String get icon => app?.iconPath ?? '';

  /// One of its windows is waiting to be looked at.
  bool get waiting => windows.any((t) => t.attention);
}

/// The pinned apps that are installed, in order, then running ones that
/// aren't pinned (in the order their first windows opened).
List<DockEntry> dockEntries(List<String> pinned, List<DesktopApp> apps, List<Toplevel> windows, DesktopApp? Function(Toplevel) appFor) {
  final byApp = <String, List<Toplevel>>{};
  final appOf = <String, DesktopApp?>{};
  for (final t in [...windows]..sort((a, b) => a.id.compareTo(b.id))) {
    final app = appFor(t);
    final id = app?.id ?? (t.appId.isEmpty ? 'window-${t.id}' : t.appId);
    (byApp[id] ??= []).add(t);
    appOf[id] = app;
  }
  final installed = {for (final a in apps) a.id: a};
  return [
    for (final id in pinned)
      if (installed[id] case final app?) DockEntry(id: id, app: app, windows: byApp.remove(id) ?? const [], pinned: true),
    for (final e in byApp.entries) DockEntry(id: e.key, app: appOf[e.key], windows: e.value, pinned: false),
  ];
}

sealed class DockAction {
  const DockAction();
}

class LaunchApp extends DockAction {
  const LaunchApp();
}

class FocusWindow extends DockAction {
  const FocusWindow(this.window);
  final int window;
}

class MinimiseWindow extends DockAction {
  const MinimiseWindow(this.window);
  final int window;
}

/// A window that is waiting comes first. Nothing running: launch. Not focused: focus (the one last used). Focused
/// with others: the next one. Focused and alone: minimise.
DockAction dockClick(List<Toplevel> windows, {int? lastUsed}) {
  if (windows.isEmpty) return const LaunchApp();
  final waiting = windows.where((t) => t.attention && !t.focused).firstOrNull;
  if (waiting != null) return FocusWindow(waiting.id);
  final at = windows.indexWhere((t) => t.focused);
  if (at >= 0) {
    return windows.length == 1 ? MinimiseWindow(windows[at].id) : FocusWindow(windows[(at + 1) % windows.length].id);
  }
  if (windows.any((t) => t.id == lastUsed)) return FocusWindow(lastUsed!);
  return FocusWindow(windows.firstWhere((t) => !t.minimized, orElse: () => windows.first).id);
}

/// Each role's candidates, the first installed one being pinned. No player
/// installed: no music tile.
const _roles = [
  ['org.forgeos.ingot', 'org.gnome.Nautilus', 'org.kde.dolphin', 'thunar', 'nemo'],
  ['org.forgeos.prospector', 'firefox', 'chromium', 'google-chrome', 'brave-browser'],
  ['org.forgeos.meniscus', 'kitty', 'Alacritty', 'foot', 'org.gnome.Console', 'org.kde.konsole'],
  ['org.forgeos.smithy', 'code', 'code-oss', 'org.forgeos.drophammer', 'org.gnome.TextEditor', 'org.kde.kate'],
  ['spotify', 'org.gnome.Rhythmbox3', 'rhythmbox', 'org.gnome.Lollypop', 'org.kde.elisa', 'io.bassi.Amberol', 'vlc'],
  ['org.forgeos.etch'],
  ['org.forgeos.firebrand', 'org.forgeos.cinder', 'steam'],
  ['org.forgeos.bloomery'],
  ['org.forgeos.temper'],
];

List<String> defaultPinned(Iterable<String> installed) {
  final have = installed.toSet();
  return [
    for (final role in _roles)
      ?role.where(have.contains).firstOrNull,
  ];
}

/// `pinned` with `moved` dropped onto `target`: before it when moving left,
/// after it when moving right. An unpinned app dropped on a pinned one is
/// pinned there.
List<String> reorder(List<String> pinned, String moved, String target) {
  if (moved == target) return pinned;
  final from = pinned.indexOf(moved), to = pinned.indexOf(target);
  final next = [...pinned]..remove(moved);
  if (to < 0) return [...next, moved];
  final at = next.indexOf(target);
  next.insert(from >= 0 && from < to ? at + 1 : at, moved);
  return next;
}
