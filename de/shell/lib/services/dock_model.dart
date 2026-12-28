// What the dock holds and what a click on it does, apart from how it looks.

import 'package:forge_bridge/forge_bridge.dart';

// A window from a box (Toplevel.boxed) is who the box was started for, and
// nothing else: its app_id and title are words it chose, and may name an app
// it is not. Every place that shows whose a window is asks here.

/// The icon of a box whose app isn't known (drawn by AppTile and AppIcon).
const unknownIcon = 'forge:unknown-app';

const unknownName = 'Unknown app';

/// The desktop entry of the app a box was started for.
DesktopApp? boxedApp(List<DesktopApp> apps, String boxed) {
  if (boxed.isEmpty) return null;
  for (final a in apps) {
    if (a.id == boxed) return a;
  }
  // What Smelter unpacked has the entry smelter-<id>.desktop.
  final unpacked = RegExp(r'^unpacked\.(.*)\.h[0-9a-f]+$').firstMatch(boxed)?[1];
  for (final a in apps) {
    if (unpacked != null && a.id.startsWith('smelter-') && _element(a.id.substring(8)) == unpacked) return a;
  }
  // An entry whose file name can't be an app id (touchstone's from_desktop).
  for (final a in apps) {
    if (!_isAppId(a.id) && 'app.local.${_element(a.id)}' == boxed) return a;
  }
  return null;
}

final _idPart = RegExp(r'^[A-Za-z_][A-Za-z0-9_-]*$');

bool _isAppId(String id) {
  final parts = id.split('.');
  return id.length <= 200 && parts.length >= 3 && parts.every(_idPart.hasMatch);
}

String _element(String text) {
  final out = String.fromCharCodes(text.runes.take(40).map((c) => RegExp(r'[A-Za-z0-9-]').hasMatch(String.fromCharCode(c)) ? c : 0x5f));
  return out.isEmpty || RegExp(r'^[0-9-]').hasMatch(out) ? '_$out' : out;
}

/// What a window's app is called: the desktop entry's name; else for a box
/// "Unknown app", and for any other window its title.
String windowName(Toplevel t, DesktopApp? app) => app?.name ?? (t.boxed != null ? unknownName : (t.title.isEmpty ? t.appId : t.title));

String windowIcon(Toplevel t, DesktopApp? app) => app?.iconPath ?? (t.boxed != null ? unknownIcon : '');

/// A notification's icon ("" for none). The daemon gives a boxed sender's
/// Touchstone id as `appIcon`, a program of the user's own a theme name or
/// nothing, and a sender it couldn't look at nothing and "Unknown app". Only
/// the user's own programs may borrow an icon by the name they give.
String notificationIcon(List<DesktopApp> apps, String appIcon, String appName, String? image) {
  if (appIcon.isEmpty && appName == unknownName) return unknownIcon;
  if (_isAppId(appIcon)) {
    final path = boxedApp(apps, appIcon)?.iconPath ?? '';
    return path.isEmpty ? unknownIcon : path;
  }
  final named = image != null && !image.startsWith('/') ? image : appIcon;
  final app = apps.where((a) => a.id == named).firstOrNull ??
      apps.where((a) => a.name == appName || (a.wmClass.isNotEmpty && a.wmClass == named)).firstOrNull;
  return app?.iconPath ?? '';
}

/// Which dock icon a window belongs under. A box with no desktop entry gets
/// its own place, under a name no desktop file or app_id can have.
String dockId(Toplevel t, DesktopApp? app) {
  if (app != null) return app.id;
  final boxed = t.boxed;
  if (boxed != null) return '\x00box:${boxed.isEmpty ? t.id : boxed}';
  return t.appId.isEmpty ? 'window-${t.id}' : t.appId;
}

class DockEntry {
  DockEntry({required this.id, required this.app, required this.windows, required this.pinned});

  /// The desktop file id; for a window with no desktop file, its app id.
  final String id;
  final DesktopApp? app;
  final List<Toplevel> windows;
  final bool pinned;

  String get name => app?.name ?? (windows.isEmpty ? id : windowName(windows.first, null));
  String get icon => windows.isEmpty ? app?.iconPath ?? '' : windowIcon(windows.first, app);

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
    final id = dockId(t, app);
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
