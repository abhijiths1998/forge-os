// The overlay surface: everything that pops up. Only shown while something
// is on it; the runner hides it otherwise, so it costs nothing at rest.
// The glass under each panel, and its coming and going, is hearth-comp's
// (services/panes.dart).

import 'package:flutter/material.dart' hide Notification;
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../forge_widgets/board.dart';
import '../services/dock_model.dart';
import '../services/pictures.dart';
import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import '../widgets/presence.dart';
import 'app_launcher.dart';
import 'calendar.dart';
import 'dock.dart' show DockMenu;
import 'focus.dart';
import 'in_use.dart';
import 'launcher.dart';
import 'panel.dart' show panelHeight, panelStyle;
import 'playing.dart';
import 'quick_settings.dart';
import 'shortcuts.dart';
import 'start_menu.dart';

/// Where the right-hand panels start and how far from the side (s.css .cc).
double overlayTop() => panelHeight() + (panelStyle() == 'still-water' ? 12 : 8);
double overlaySide() => panelStyle() == 'still-water' ? 14 : 12;

class OverlaySurface extends StatelessWidget {
  const OverlaySurface({super.key});

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final top = overlayTop(), side = overlaySide();
    final screen = MediaQuery.sizeOf(context);

    PresenceItem item(Object key, String zone, Widget child) => PresenceItem(key, Stack(children: [child]), zone: zone);
    final popups = <PresenceItem>[
      if (s.popup == Popup.start) item(Popup.start, 'board', Positioned(top: top, left: side, child: StartMenu())),
      if (s.popup == Popup.apps) item(Popup.apps, PresenceItem.full, const Positioned.fill(child: AppLauncher())),
      if (s.popup == Popup.launcher) item(Popup.launcher, 'centre', Positioned(top: launcherTop(screen), left: 0, right: 0, child: Center(child: Launcher()))),
      if (s.popup == Popup.shortcuts) item(Popup.shortcuts, 'centre', Center(child: ShortcutPanel())),
      if (s.popup == Popup.calendar) item(Popup.calendar, 'centre', Positioned(top: top, left: 0, right: 0, child: Center(child: CalendarPopup()))),
      if (s.popup == Popup.power) item(Popup.power, 'centre', Center(child: PowerMenu(p: p))),
      if (s.popup == Popup.dockMenu && s.dockMenu != null) item((Popup.dockMenu, s.dockMenu!.id), 'dock', DockMenu(menu: s.dockMenu!)),
      if (s.popup == Popup.widgets) item(Popup.widgets, 'board', Positioned(top: top, left: side, bottom: 12, child: WidgetBoard())),
      if (s.popup == Popup.inUse) item(Popup.inUse, 'right', Positioned(top: top, right: side, child: InUsePopup())),
      if (s.popup == Popup.quickSettings) item(Popup.quickSettings, 'right', Positioned(top: top, right: side, child: QuickSettings())),
      if (s.popup == Popup.notifications)
        item(Popup.notifications, 'right', Positioned(top: top, right: side, bottom: 12, child: Align(alignment: Alignment.topRight, child: NotificationCentre(p: p)))),
      if (s.popup == Popup.focusAsk && s.focusAsk != null) item((Popup.focusAsk, s.focusAsk!.key), 'centre', Center(child: FocusQuestion(ask: s.focusAsk!))),
      if (s.osd != null) PresenceItem('osd', Stack(children: [Positioned(bottom: 108, left: 0, right: 0, child: Center(child: Osd(info: s.osd!, p: p)))])),
    ];
    return Material(
      color: Colors.transparent,
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): s.dismissPopup},
        child: Focus(
          autofocus: true,
          // Keyed: the click catcher comes and goes, and unkeyed siblings
          // would be rebuilt with it, dropping what is still fading out.
          child: Stack(
            children: [
              if (s.popup != Popup.none)
                Positioned.fill(key: const ValueKey('away'), child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: s.dismissPopup)),
              Positioned.fill(
                key: const ValueKey('panels'),
                child: Presence(
                  items: popups,
                  builder: (children) => Stack(children: [for (final c in children) Positioned.fill(key: c.key, child: c)]),
                ),
              ),
              Positioned(key: const ValueKey('toasts'), top: top, right: side, child: Toasts(p: p)),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- toasts ----------------------------------------------------------------------

/// New notifications, top right, each on a pane of its own; hidden while a
/// popup is open.
class Toasts extends StatefulWidget {
  const Toasts({super.key, required this.p});
  final ForgePalette p;

  @override
  State<Toasts> createState() => _ToastsState();
}

class _ToastsState extends State<Toasts> {
  final _key = GlobalKey();

  void _report() {
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final at = box.localToGlobal(Offset.zero);
    ShellState.instance.setToastRects([if (box.size.height > 0) at & box.size]);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
    final s = ShellState.instance;
    final open = s.popup == Popup.none;
    return Presence(
      hidden: !open,
      items: [
        if (open)
          for (final t in s.toasts)
            PresenceItem(t.notification.id, Padding(padding: const EdgeInsets.only(bottom: 10), child: ToastCard(n: t.notification, p: widget.p))),
      ],
      builder: (children) => Column(key: _key, mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: children),
    );
  }
}

/// A toast: click to act on it, drag it off to the side, or close it.
class ToastCard extends StatefulWidget {
  const ToastCard({super.key, required this.n, required this.p});
  final Notification n;
  final ForgePalette p;

  @override
  State<ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<ToastCard> {
  double _drag = 0;
  bool _hover = false;

  void _dismiss() {
    final s = ShellState.instance;
    s.dismissToast(widget.n.id);
    s.daemon(Request.notificationDismiss(id: widget.n.id));
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final n = widget.n;
    final style = StillWater.of(widget.p);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onHorizontalDragUpdate: (d) => setState(() => _drag = (_drag + d.delta.dx).clamp(0.0, 400.0)),
        onHorizontalDragEnd: (d) {
          if (_drag > 100 || (d.primaryVelocity ?? 0) > 600) {
            _dismiss();
          } else {
            setState(() => _drag = 0);
          }
        },
        child: Transform.translate(
          offset: Offset(_drag, 0),
          child: GlassPanel(
            id: PaneId.toast(n.id),
            palette: widget.p,
            width: 360,
            padding: const EdgeInsets.all(14),
            radius: 22,
            origin: Alignment.topRight,
            onTap: () {
              if (n.actions.any((a) => a.key == 'default')) s.daemon(Request.notificationAction(id: n.id, action: 'default'));
              _dismiss();
              // Focus's words lead to what it held.
              if (n.appIcon == 'forge-focus') s.toggle(Popup.notifications);
            },
            child: Stack(children: [
              NotificationBody(n: n, style: style, bodyLines: 2),
              if (_hover)
                Positioned(
                  top: 0,
                  right: 0,
                  child: CloseDot(style: style, onTap: _dismiss),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The round close button that shows on hover.
class CloseDot extends StatelessWidget {
  const CloseDot({super.key, required this.style, required this.onTap});
  final StillWater style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Press(
        key: const ValueKey('close'),
        onTap: onTap,
        fill: style.selected,
        radius: 11,
        width: 22,
        height: 22,
        child: Center(child: LineIcon('x', size: 12, color: style.ink)),
      );
}

/// Icon, one line of title, the text under it and the sender's buttons.
class NotificationBody extends StatelessWidget {
  const NotificationBody({super.key, required this.n, required this.style, required this.bodyLines});
  final Notification n;
  final StillWater style;
  final int bodyLines;

  static String strip(String body) => body.replaceAll(RegExp(r'<[^>]*>'), '');

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    // Pictures are shown only from the daemon's own folder, where it writes
    // its own copies. Any other path, and any icon name, gets the app's icon.
    final own = n.image != null && inDaemonFolder(n.image!);
    final image = notificationIcon(s.apps, n.appIcon, n.appName, n.image);
    final critical = n.urgency >= 2;
    final actions = [for (final a in n.actions) if (a.key != 'default') a];
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (own)
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Picture(n.image!, size: 40, within: daemonFolder(), generation: n.timeMs.hashCode, fallback: AppTile(path: image, name: n.appName, size: 40)),
        )
      else if (image.isNotEmpty)
        AppTile(path: image, name: n.appName, size: 40)
      else
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(12)),
          child: LineIcon(n.appIcon == 'forge-focus' ? 'focus' : 'bell', size: 18, color: critical ? s.palette.negative : style.ink),
        ),
      const SizedBox(width: 13),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Padding(
            // Clear of the close button.
            padding: const EdgeInsets.only(right: 24),
            child: Text(n.summary.isEmpty ? n.appName : n.summary, style: style.strong, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (n.body.isNotEmpty) Text(strip(n.body), maxLines: bodyLines, overflow: TextOverflow.ellipsis, style: style.small),
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final a in actions)
                  Press(
                    onTap: () => s.daemon(Request.notificationAction(id: n.id, action: a.key)),
                    fill: style.fill,
                    radius: 10,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    child: Text(a.label, style: style.small.copyWith(color: style.ink)),
                  ),
              ]),
            ),
        ]),
      ),
    ]);
  }
}

// ---- notification centre -----------------------------------------------------------

class NotificationCentre extends StatelessWidget {
  const NotificationCentre({super.key, required this.p});
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final style = StillWater.of(p);
    final list = (s.system?.notifications ?? const <Notification>[]).reversed.toList();
    final media = s.system?.media;
    final dnd = s.system?.dnd ?? false;
    return GlassPanel(
      id: PaneId.notifications,
      palette: p,
      width: 384,
      padding: const EdgeInsets.all(12),
      radius: 26,
      origin: Alignment.topCenter,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 0, 0),
          child: Row(children: [
            Expanded(child: Text('Notifications', style: style.strong.copyWith(fontSize: 15.5))),
            Press(
              key: const ValueKey('quiet'),
              onTap: () => s.daemon(Request.setDnd(enabled: !dnd)),
              fill: dnd ? style.accent : style.fill,
              hover: dnd ? style.accent.withValues(alpha: 0.9) : style.selected,
              radius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                LineIcon('bell-off', size: 13, color: dnd ? style.onAccent : style.ink),
                const SizedBox(width: 6),
                Text('Quiet', style: style.small.copyWith(color: dnd ? style.onAccent : style.ink)),
              ]),
            ),
          ]),
        ),
        if (media != null)
          Container(
            margin: const EdgeInsets.only(top: 10),
            height: 82,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(14)),
            child: PlayingRow(m: media, style: style),
          ),
        const SizedBox(height: 10),
        if (list.isEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 28), child: Center(child: Text('Nothing new', style: style.small)))
        else
          Flexible(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final n in list) Padding(padding: const EdgeInsets.only(bottom: 8), child: _Kept(key: ValueKey(n.id), n: n, style: style)),
              ]),
            ),
          ),
        if (list.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Press(
              onTap: () => s.daemon(const Request.notificationClearAll()),
              fill: style.fill,
              radius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Text('Clear all', style: style.small.copyWith(color: style.ink)),
            ),
          ),
      ]),
    );
  }
}

/// A notification in the centre's list.
class _Kept extends StatefulWidget {
  const _Kept({super.key, required this.n, required this.style});
  final Notification n;
  final StillWater style;

  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final n = widget.n;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Press(
        onTap: n.actions.any((a) => a.key == 'default') ? () => s.daemon(Request.notificationAction(id: n.id, action: 'default')) : null,
        fill: widget.style.fill,
        radius: 14,
        padding: const EdgeInsets.all(12),
        child: Stack(children: [
          NotificationBody(n: n, style: widget.style, bodyLines: 4),
          if (_hover) Positioned(top: 0, right: 0, child: CloseDot(style: widget.style, onTap: () => s.daemon(Request.notificationDismiss(id: n.id)))),
        ]),
      ),
    );
  }
}

// ---- OSD -----------------------------------------------------------------------------

class Osd extends StatelessWidget {
  const Osd({super.key, required this.info, required this.p});
  final OsdInfo info;
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final style = StillWater.of(p);
    final (icon, max) = switch (info.kind) {
      OsdKind.volume => (info.muted || info.value == 0 ? 'volume-x' : 'volume-2', 100),
      OsdKind.mic => (info.muted ? 'mic-off' : 'mic', 100),
      OsdKind.brightness => ('sun', 100),
      OsdKind.powerProfile => ('zap', 0),
      OsdKind.thermal => ('thermometer', 0),
      null => ('monitor', 0),
    };
    return IgnorePointer(
      child: GlassPanel(
        id: PaneId.osd,
        palette: p,
        width: 280,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        radius: 24,
        origin: Alignment.bottomCenter,
        child: SizedBox(
          height: 48,
          child: Row(children: [
            LineIcon(icon, size: 18, color: style.ink),
            const SizedBox(width: 14),
            Expanded(
              child: max > 0
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: info.muted ? 0 : (info.value / max).clamp(0.0, 1.0),
                        minHeight: 6,
                        color: style.ink,
                        backgroundColor: style.selected,
                      ),
                    )
                  : Semantics(liveRegion: info.kind == null, child: Text(info.label, style: style.strong, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ),
            if (max > 0) ...[
              const SizedBox(width: 14),
              SizedBox(
                width: 40,
                child: Text(info.muted ? 'Off' : '${info.value}%', textAlign: TextAlign.right, style: style.body.copyWith(fontFeatures: tabularFigures)),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

// ---- power menu --------------------------------------------------------------------------

class PowerMenu extends StatelessWidget {
  const PowerMenu({super.key, required this.p});
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final style = StillWater.of(p);
    Widget item(String icon, String label, PowerAction a, {bool danger = false}) => Press(
          onTap: () {
            s.closePopup();
            if (a == PowerAction.lock) {
              s.comp(const Request.lock());
            } else {
              s.daemon(Request.power(action: a));
            }
          },
          radius: 16,
          width: 100,
          height: 92,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: style.fill, shape: BoxShape.circle),
              child: LineIcon(icon, size: 20, color: danger ? p.negative : style.ink),
            ),
            const SizedBox(height: 9),
            Text(label, style: style.body),
          ]),
        );
    return GlassPanel(
      id: PaneId.power,
      palette: p,
      padding: const EdgeInsets.all(12),
      radius: 28,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        item('lock', 'Lock', PowerAction.lock),
        item('moon', 'Sleep', PowerAction.suspend),
        item('log-out', 'Log out', PowerAction.logout),
        item('rotate-ccw', 'Restart', PowerAction.reboot, danger: true),
        item('power', 'Shut down', PowerAction.shutdown, danger: true),
      ]),
    );
  }
}
