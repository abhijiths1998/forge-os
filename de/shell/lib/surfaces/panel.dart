// The top panel: Forge button (launcher), workspaces, the taskbar, the
// clock (notifications), live CPU/RAM/temperature (Forge Thermal opens on
// click), status icons (quick settings) and the shortcut-panel button.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';

import '../services/shell_state.dart';
import '../widgets/common.dart';

class PanelSurface extends StatelessWidget {
  const PanelSurface({super.key});

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    if (Platform.environment.containsKey('FORGE_SHELL_DEBUG')) {
      stderr.writeln('panel build: ws=${s.workspaces.length} top=${s.toplevels.length} sys=${s.system != null}');
    }
    final p = s.palette;
    return Material(
      // Transparent: the compositor draws frosted glass behind "forge-bar".
      color: p.window.withValues(alpha: 0.55),
      child: DefaultTextStyle(
        style: TextStyle(color: p.text, fontSize: 13),
        child: IconTheme(
          data: IconThemeData(color: p.text, size: 18),
          child: Row(
            children: [
              const SizedBox(width: 6),
              HoverButton(
                tooltip: 'Apps (Super)',
                selected: s.popup == Popup.launcher,
                onTap: () => s.toggle(Popup.launcher),
                child: Row(children: [
                  Icon(Icons.local_fire_department_rounded, color: p.accent, size: 20),
                  const SizedBox(width: 6),
                  const Text('Forge', style: TextStyle(fontWeight: FontWeight.w600)),
                ]),
              ),
              const SizedBox(width: 4),
              _Workspaces(),
              const SizedBox(width: 8),
              Expanded(child: _Taskbar()),
              if (s.config?.panel.showSystemStats ?? true) _Stats(),
              _StatusIcons(),
              _Clock(),
              HoverButton(
                tooltip: 'Shortcut panel (Super+K)',
                selected: s.popup == Popup.shortcuts,
                onTap: () => s.toggle(Popup.shortcuts),
                child: const Icon(Icons.apps_rounded),
              ),
              HoverButton(
                tooltip: 'Power',
                onTap: () => s.toggle(Popup.power),
                child: const Icon(Icons.power_settings_new_rounded),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}

class _Workspaces extends StatelessWidget {
  const _Workspaces();

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    return Row(
      children: [
        for (final w in s.workspaces)
          Tooltip(
            message: 'Workspace ${w.name}${w.tiling ? ' (tiled)' : ''} · ${w.windows} window${w.windows == 1 ? '' : 's'}',
            waitDuration: const Duration(milliseconds: 600),
            child: GestureDetector(
              onTap: () => s.comp(Request.switchWorkspace(workspace: w.id)),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  width: w.active ? 26 : (w.windows > 0 ? 12 : 9),
                  height: w.active ? 12 : (w.windows > 0 ? 12 : 9),
                  decoration: BoxDecoration(
                    color: w.active ? p.accent : p.text.withValues(alpha: w.windows > 0 ? 0.55 : 0.25),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Taskbar extends StatelessWidget {
  const _Taskbar();

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final here = s.toplevels.where((t) => t.workspace == s.activeWorkspace).toList()..sort((a, b) => a.id.compareTo(b.id));
    return ListView(
      scrollDirection: Axis.horizontal,
      children: [
        for (final t in here)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
            child: HoverButton(
              selected: t.focused,
              tooltip: t.title,
              onTap: () {
                if (t.focused) {
                  s.comp(Request.minimizeWindow(window: t.id));
                } else {
                  s.comp(Request.focusWindow(window: t.id));
                }
              },
              onSecondaryTap: () => s.comp(Request.closeWindow(window: t.id)),
              child: Row(children: [
                AppIcon(path: s.appFor(t)?.iconPath ?? '', name: s.appFor(t)?.name ?? t.appId, size: 18),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    t.title.isEmpty ? t.appId : t.title,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: t.minimized ? p.dimText : p.text),
                  ),
                ),
              ]),
            ),
          ),
      ],
    );
  }
}

/// CPU %, RAM, CPU temperature: Forge's own system readout.
class _Stats extends StatelessWidget {
  const _Stats();

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final sys = s.system;
    if (sys == null) return const SizedBox();
    final st = sys.system;
    final t = sys.thermal.cpuTemp;
    final hot = (t ?? 0) >= 85;
    return HoverButton(
      tooltip: 'Open Forge Thermal · profile ${sys.thermal.profile}${sys.thermal.heldByGame ? ' (held by a game)' : ''}',
      onTap: () => s.run(s.defaultApp('thermal')),
      child: Row(children: [
        const Icon(Icons.memory_rounded, size: 16),
        const SizedBox(width: 4),
        Text('${st.cpuPercent.round()}%'),
        const SizedBox(width: 10),
        Text('${(st.memUsedMb / 1024).toStringAsFixed(1)}G'),
        if ((s.config?.panel.showTemperature ?? true) && t != null) ...[
          const SizedBox(width: 10),
          Icon(Icons.thermostat_rounded, size: 16, color: hot ? s.palette.negative : null),
          Text('${t.round()}°', style: TextStyle(color: hot ? s.palette.negative : null)),
        ],
      ]),
    );
  }
}

class _StatusIcons extends StatelessWidget {
  const _StatusIcons();

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final sys = s.system;
    final icons = <Widget>[];
    if (sys != null) {
      final n = sys.network;
      icons.add(Icon(n.wired
          ? Icons.lan_rounded
          : !n.wifiEnabled
              ? Icons.wifi_off_rounded
              : n.ssid == null
                  ? Icons.wifi_find_rounded
                  : n.signal > 66
                      ? Icons.wifi_rounded
                      : n.signal > 33
                          ? Icons.wifi_2_bar_rounded
                          : Icons.wifi_1_bar_rounded));
      if (sys.bluetooth.available && sys.bluetooth.enabled) icons.add(const Icon(Icons.bluetooth_rounded));
      final a = sys.audio;
      icons.add(Icon(a.muted || a.volume == 0
          ? Icons.volume_off_rounded
          : a.volume < 50
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded));
      if (sys.dnd) icons.add(const Icon(Icons.do_not_disturb_on_rounded));
      final b = sys.battery;
      if (b.available) {
        icons.add(Row(children: [
          Icon(b.charging || b.plugged ? Icons.battery_charging_full_rounded : _battery(b.percent)),
          Text('${b.percent}%'),
        ]));
      }
    } else {
      icons.add(const Icon(Icons.tune_rounded));
    }
    return HoverButton(
      tooltip: 'Quick settings (Super+A)',
      selected: s.popup == Popup.quickSettings,
      onTap: () => s.toggle(Popup.quickSettings),
      child: Row(children: [for (final i in icons) Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: i)]),
    );
  }

  IconData _battery(int p) => p > 90
      ? Icons.battery_full_rounded
      : p > 60
          ? Icons.battery_5_bar_rounded
          : p > 35
              ? Icons.battery_3_bar_rounded
              : p > 15
                  ? Icons.battery_2_bar_rounded
                  : Icons.battery_alert_rounded;
}

class _Clock extends StatefulWidget {
  const _Clock();

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> {
  Timer? _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  /// Wakes once a minute (once a second only with seconds shown).
  void _schedule() {
    final secs = ShellState.instance.config?.panel.clockSeconds ?? false;
    final now = DateTime.now();
    final wait = secs ? Duration(milliseconds: 1000 - now.millisecond) : Duration(seconds: 60 - now.second);
    _timer = Timer(wait, () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final c = s.config?.panel;
    final h24 = c?.clock24H ?? false;
    final hour = h24 ? _now.hour : (_now.hour % 12 == 0 ? 12 : _now.hour % 12);
    final mm = _now.minute.toString().padLeft(2, '0');
    final ss = (c?.clockSeconds ?? false) ? ':${_now.second.toString().padLeft(2, '0')}' : '';
    final ampm = h24 ? '' : (_now.hour < 12 ? ' AM' : ' PM');
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final unread = s.system?.notifications.length ?? 0;
    return HoverButton(
      tooltip: 'Notifications (Super+N)',
      selected: s.popup == Popup.notifications,
      onTap: () => s.toggle(Popup.notifications),
      child: Row(children: [
        Text('${days[_now.weekday - 1]} ${_now.day} ${months[_now.month - 1]}  ', style: TextStyle(color: s.palette.dimText)),
        Text('$hour:$mm$ss$ampm', style: const TextStyle(fontWeight: FontWeight.w600)),
        if (unread > 0) ...[
          const SizedBox(width: 6),
          Container(width: 7, height: 7, decoration: BoxDecoration(color: s.palette.accent, shape: BoxShape.circle)),
        ],
      ]),
    );
  }
}
