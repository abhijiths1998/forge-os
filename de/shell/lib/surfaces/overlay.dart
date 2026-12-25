// The overlay surface: everything that pops up. Only shown while something
// is on it; the runner hides it otherwise, so it costs nothing at rest.

import 'package:flutter/material.dart' hide Notification;
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/shell_state.dart';
import '../forge_widgets/board.dart';
import '../widgets/common.dart';
import 'dock.dart' show DockMenu;
import 'launcher.dart';
import 'panel.dart' show panelHeight, panelStyle;
import 'quick_settings.dart';
import 'shortcuts.dart';

class OverlaySurface extends StatelessWidget {
  const OverlaySurface({super.key});

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final top = panelHeight() + (panelStyle() == 'still-water' ? 12 : 8);
    return Material(
      color: Colors.transparent,
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): s.closePopup},
        child: Focus(
          autofocus: true,
          child: Stack(
            children: [
              if (s.popup != Popup.none)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: s.closePopup,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      color: s.popup == Popup.launcher || s.popup == Popup.shortcuts || s.popup == Popup.power
                          ? Colors.black.withValues(alpha: 0.25)
                          : Colors.transparent,
                    ),
                  ),
                ),
              if (s.popup == Popup.launcher) Center(child: Launcher()),
              if (s.popup == Popup.shortcuts) Center(child: ShortcutPanel()),
              if (s.popup == Popup.power) Center(child: _PowerMenu(p: p)),
              if (s.popup == Popup.dockMenu && s.dockMenu != null) DockMenu(menu: s.dockMenu!),
              if (s.popup == Popup.widgets) Positioned(top: top, left: 12, bottom: 12, child: WidgetBoard()),
              if (s.popup == Popup.quickSettings) Positioned(top: top, right: 12, child: QuickSettings()),
              if (s.popup == Popup.notifications) Positioned(top: top, right: 12, bottom: 12, child: _NotificationCentre(p: p)),
              if (s.popup == Popup.none && s.toasts.isNotEmpty) Positioned(top: top, right: 12, child: _Toasts(p: p)),
              if (s.osd != null) Positioned(bottom: 80, left: 0, right: 0, child: Center(child: _Osd(info: s.osd!, p: p))),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- toasts ----------------------------------------------------------------------

class _Toasts extends StatefulWidget {
  const _Toasts({required this.p});
  final ForgePalette p;

  @override
  State<_Toasts> createState() => _ToastsState();
}

class _ToastsState extends State<_Toasts> {
  final _key = GlobalKey();

  void _report() {
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final at = box.localToGlobal(Offset.zero);
    ShellState.instance.setToastRects([at & box.size]);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
    final s = ShellState.instance;
    return Column(
      key: _key,
      mainAxisSize: MainAxisSize.min,
      children: [for (final t in s.toasts) Padding(padding: const EdgeInsets.only(bottom: 8), child: NotificationCard(n: t.notification, p: widget.p, toast: true))],
    );
  }
}

class NotificationCard extends StatelessWidget {
  const NotificationCard({super.key, required this.n, required this.p, this.toast = false});
  final Notification n;
  final ForgePalette p;
  final bool toast;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final image = n.image ?? (n.appIcon.startsWith('/') ? n.appIcon : null);
    return GlassPanel(
      palette: p,
      width: 360,
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (image != null) Padding(padding: const EdgeInsets.only(right: 10), child: AppIcon(path: image, name: n.appName, size: 36))
          else Padding(padding: const EdgeInsets.only(right: 10), child: Icon(Icons.notifications_rounded, color: n.urgency >= 2 ? p.negative : p.accent)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(n.appName, style: TextStyle(fontSize: 11, color: p.dimText)),
                Text(n.summary, style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
                if (n.body.isNotEmpty) Text(_strip(n.body), maxLines: toast ? 3 : 6, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.dimText)),
                if (n.actions.isNotEmpty)
                  Wrap(spacing: 6, children: [
                    for (final a in n.actions.where((a) => a.key != 'default'))
                      TextButton(onPressed: () => s.daemon(Request.notificationAction(id: n.id, action: a.key)), child: Text(a.label)),
                  ]),
              ],
            ),
          ),
          IconButton(
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            onPressed: () {
              if (toast) s.dismissToast(n.id);
              s.daemon(Request.notificationDismiss(id: n.id));
            },
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }

  static String _strip(String body) => body.replaceAll(RegExp(r'<[^>]*>'), '');
}

class _NotificationCentre extends StatelessWidget {
  const _NotificationCentre({required this.p});
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final list = (s.system?.notifications ?? const <Notification>[]).reversed.toList();
    final media = s.system?.media;
    return GlassPanel(
      palette: p,
      width: 384,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text('Notifications', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text)),
            const Spacer(),
            Text('Do not disturb', style: TextStyle(color: p.dimText)),
            Switch(value: s.system?.dnd ?? false, onChanged: (v) => s.daemon(Request.setDnd(enabled: v))),
          ]),
          if (media != null) ...[const SizedBox(height: 8), MediaCard(m: media, p: p)],
          const SizedBox(height: 8),
          Expanded(
            child: list.isEmpty
                ? Center(child: Text('Nothing new', style: TextStyle(color: p.dimText)))
                : ListView(children: [for (final n in list) Padding(padding: const EdgeInsets.only(bottom: 8), child: NotificationCard(n: n, p: p))]),
          ),
          if (list.isNotEmpty)
            Align(alignment: Alignment.centerRight, child: TextButton(onPressed: () => s.daemon(const Request.notificationClearAll()), child: const Text('Clear all'))),
        ],
      ),
    );
  }
}

class MediaCard extends StatelessWidget {
  const MediaCard({super.key, required this.m, required this.p});
  final Media m;
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final art = m.artUrl.startsWith('file://') ? Uri.parse(m.artUrl).toFilePath() : '';
    return GlassCard(
      palette: p,
      padding: const EdgeInsets.all(10),
      child: Row(children: [
        AppIcon(path: art, name: m.player, size: 44),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(m.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.dimText)),
          ]),
        ),
        IconButton(onPressed: m.canPrevious ? () => s.daemon(const Request.media(action: MediaAction.previous)) : null, icon: const Icon(Icons.skip_previous_rounded)),
        IconButton(
          onPressed: () => s.daemon(const Request.media(action: MediaAction.playPause)),
          icon: Icon(m.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        ),
        IconButton(onPressed: m.canNext ? () => s.daemon(const Request.media(action: MediaAction.next)) : null, icon: const Icon(Icons.skip_next_rounded)),
      ]),
    );
  }
}

// ---- OSD -----------------------------------------------------------------------------

class _Osd extends StatelessWidget {
  const _Osd({required this.info, required this.p});
  final OsdInfo info;
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final (icon, max) = switch (info.kind) {
      OsdKind.volume => (info.muted || info.value == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded, 100),
      OsdKind.mic => (info.muted ? Icons.mic_off_rounded : Icons.mic_rounded, 100),
      OsdKind.brightness => (Icons.brightness_6_rounded, 100),
      OsdKind.powerProfile => (Icons.bolt_rounded, 0),
      OsdKind.thermal => (Icons.thermostat_rounded, 0),
    };
    return IgnorePointer(
      child: GlassPanel(
        palette: p,
        width: 300,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Icon(icon, color: p.text),
          const SizedBox(width: 12),
          Expanded(
            child: max > 0
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: info.muted ? 0 : (info.value / max).clamp(0.0, 1.0),
                      minHeight: 6,
                      color: p.accent,
                      backgroundColor: p.text.withValues(alpha: 0.15),
                    ),
                  )
                : Text(info.label, style: TextStyle(color: p.text)),
          ),
          if (max > 0) ...[const SizedBox(width: 12), Text(info.muted ? 'Muted' : '${info.value}%', style: TextStyle(color: p.text))],
        ]),
      ),
    );
  }
}

// ---- power menu --------------------------------------------------------------------------

class _PowerMenu extends StatelessWidget {
  const _PowerMenu({required this.p});
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    Widget item(IconData icon, String label, PowerAction a, {bool danger = false}) => Padding(
          padding: const EdgeInsets.all(6),
          child: GlassCard(
            palette: p,
            onTap: () {
              s.closePopup();
              if (a == PowerAction.lock) {
                s.comp(const Request.lock());
              } else {
                s.daemon(Request.power(action: a));
              }
            },
            child: SizedBox(
              width: 96,
              height: 84,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 30, color: danger ? p.negative : p.text),
                const SizedBox(height: 8),
                Text(label),
              ]),
            ),
          ),
        );
    return GlassPanel(
      palette: p,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        item(Icons.lock_rounded, 'Lock', PowerAction.lock),
        item(Icons.bedtime_rounded, 'Sleep', PowerAction.suspend),
        item(Icons.logout_rounded, 'Log out', PowerAction.logout),
        item(Icons.restart_alt_rounded, 'Restart', PowerAction.reboot, danger: true),
        item(Icons.power_settings_new_rounded, 'Shut down', PowerAction.shutdown, danger: true),
      ]),
    );
  }
}
