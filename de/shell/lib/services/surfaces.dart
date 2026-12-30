// What each surface shows, so that it's rebuilt only when that changes: an
// idle desktop draws nothing (main.dart).

import 'package:flutter/foundation.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import '../forge_widgets/gate.dart';
import '../surfaces/panel.dart';
import '../widgets/common.dart';
import 'access.dart';
import 'focus.dart';
import 'selected.dart';
import 'shell_state.dart';

final _surfaces = <String, Listenable>{};

Listenable surfaceChanges(String role) => _surfaces[role] ??= Selected(role == 'widgets' ? DesktopGate.instance : ShellState.instance, () => _signature(role));

int _always = 0;

Object _signature(String role) {
  final s = ShellState.instance;
  final sys = s.system;
  // A new palette or config object is a change; so are new icons and apps.
  final look = [identityHashCode(s.palette), identityHashCode(s.config), iconGeneration, identityHashCode(s.apps)];
  switch (role) {
    case 'ask':
      final q = Access.instance.shown;
      return [look, q?.id, q?.nonce, Access.instance.gone.length, Access.instance.apps[q?.app]?.downloaded].toString();
    case 'overlay':
      // Anything open redraws as before; nothing open, nothing to draw.
      return s.popup == Popup.none && s.toasts.isEmpty && s.osd == null ? '$look idle' : ++_always;
    case 'dock':
      return [
        look,
        s.locked,
        s.popup == Popup.dockMenu,
        s.dockPinned.join(','),
        for (final t in s.toplevels) '${t.id}:${t.appId}:${t.boxed}:${t.attention}:${s.appFor(t) == null ? t.title : ''}',
      ].toString();
    case 'playing':
      return [look, s.locked, sys?.media, identityHashCode(s.mediaAt)].toString();
    case 'widgets':
      final store = WidgetsStore.instance;
      // The big clock keeps its own time; other widgets read the state.
      final reads = store.desktop.any((w) => !(widgetKinds[w.kind]?.bare ?? false));
      return [look, DesktopGate.instance.paused, store.revision, identityHashCode(s.backdrop), if (reads) _glance(sys)].toString();
    default:
      final still = panelStyle() == 'still-water';
      return [
        look,
        s.activeWorkspace,
        s.keepAwake,
        Access.instance.useKey,
        _glance(sys),
        s.popup == Popup.start,
        // The still-water pill shows live figures; ShellState decides which
        // ticks move them enough to draw.
        if (still) s.statsSerial,
        for (final t in s.toplevels) '${t.id}:${t.appId}:${t.boxed}:${t.workspace}:${t.attention}${still ? '' : ':${t.minimized}:${t.focused}:${t.title}'}',
        // The other styles show the open popup, dots per workspace and stats.
        if (!still) ...[s.popup, for (final w in s.workspaces) '${w.id}:${w.windows}:${w.tiling}', _stats(sys)],
      ].toString();
  }
}

/// What the panel's status icons show of the daemon's state.
String _glance(DaemonState? d) {
  if (d == null) return '';
  final n = d.network, b = d.bluetooth, a = d.audio, bat = d.battery;
  return [
    n.available, n.wired, n.wifiEnabled, n.ssid == null, n.signal ~/ 34,
    b.available, b.enabled,
    a.available, a.muted, a.volume == 0 ? -1 : a.volume ~/ 34,
    bat.available, bat.percent, bat.charging,
    d.dnd, d.notifications.length, d.media?.title, d.media?.playing, focusKey(d.focus),
  ].join('|');
}

String _stats(DaemonState? d) {
  if (d == null) return '';
  return '${d.system.cpuPercent.round()} ${d.system.memUsedMb ~/ 100} ${d.thermal.cpuTemp?.round()} ${d.thermal.profile} ${d.audio.volume} ${d.battery.plugged}';
}
