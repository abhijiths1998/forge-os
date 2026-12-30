// The top panel: Forge button (launcher), workspaces, the taskbar, the
// clock (notifications), live CPU/RAM/temperature (Quench opens on
// click), status icons (quick settings) and the shortcut-panel button.
//
// panel.style picks the layout, in the spirit of Waybar themes; colours
// always come from the Forge theme (theme.json), so every style follows
// the accent and the wallpaper:
//   still-water  the default: three pills (still_water_bar.dart)
//   classic   full width, glass edge to edge
//   floating  one capsule, detached from the screen edges
//   islands   three capsules: launcher+workspaces+windows | clock | status
//   pills     a capsule per module
//   minimal   one slim centred capsule: workspaces, clock, status
// Outside classic, the panel reports each capsule to the runner (input
// region), and hearth-comp draws a glass capsule behind each one. The glass,
// its tint and its lit rim are all hearth-comp's: the panel paints no fill
// or border of its own, only what sits on the glass.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart' show StillWater;

import '../services/focus.dart';
import '../services/dock_model.dart';
import '../services/access.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import '../widgets/spark.dart';
import 'focus.dart';
import 'in_use.dart';
import 'still_water_bar.dart';

/// The layouts Temper offers, in its order.
const panelStyles = ['still-water', 'classic', 'floating', 'islands', 'pills', 'minimal'];

/// The style in force (an unknown name gets the default).
String panelStyle() {
  final style = ShellState.instance.config?.panel.style;
  return panelStyles.contains(style) ? style! : panelStyles.first;
}

/// How much of the screen the panel reserves.
double panelHeight() => panelStyle() == 'still-water' ? stillWaterBarHeight : (ShellState.instance.config?.panel.height ?? 36).toDouble();

class PanelSurface extends StatelessWidget {
  const PanelSurface({super.key});

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    if (Platform.environment.containsKey('FORGE_SHELL_DEBUG')) {
      stderr.writeln('panel build: ws=${s.workspaces.length} top=${s.toplevels.length} sys=${s.system != null}');
    }
    final p = s.palette;
    final style = panelStyle();
    _Capsule.used.clear();
    if (style == 'still-water') {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reportPills());
      return Material(
        color: Colors.transparent,
        child: StillWaterBar(leftKey: _pills3[0], centreKey: _pills3[1], rightKey: _pills3[2]),
      );
    }
    final body = switch (style) {
      'floating' => _floating(),
      'islands' => _islands(),
      'pills' => _pills(),
      'minimal' => _minimal(),
      _ => _classic(),
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => _Capsule.report());
    return Material(
      // The compositor draws the glass behind "forge-bar" (the whole bar in
      // classic, each capsule otherwise).
      color: Colors.transparent,
      child: DefaultTextStyle(
        style: TextStyle(color: p.text, fontSize: 13),
        child: IconTheme(data: IconThemeData(color: p.text, size: 18), child: body),
      ),
    );
  }

  static final _pills3 = [GlobalKey(), GlobalKey(), GlobalKey()];

  static void _reportPills() {
    final rects = <Rect>[];
    for (final k in _pills3) {
      final box = k.currentContext?.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) rects.add(box.localToGlobal(Offset.zero) & box.size);
    }
    ShellState.instance.setPanelParts(rects, panelHeight().round());
  }

  Widget _classic() => Row(children: [
        const SizedBox(width: 6),
        _forgeButton(),
        const SizedBox(width: 4),
        _Workspaces(),
        const SizedBox(width: 8),
        Expanded(child: _Taskbar()),
        if (ShellState.instance.config?.panel.showSystemStats ?? true) _Stats(),
        _StatusIcons(),
        _Clock(),
        _shortcutsButton(),
        _powerButton(),
        const SizedBox(width: 6),
      ]);

  Widget _floating() => _Edge(
        child: _Capsule(
          name: 'bar',
          expand: true,
          child: Row(children: [
            _forgeButton(),
            _Workspaces(),
            const SizedBox(width: 8),
            Expanded(child: _Taskbar()),
            if (ShellState.instance.config?.panel.showSystemStats ?? true) _Stats(),
            _StatusIcons(),
            _Clock(),
            _shortcutsButton(),
            _powerButton(),
          ]),
        ),
      );

  Widget _islands() => _Edge(
        child: _ThreeWay(
          left: _Capsule(
            name: 'left',
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              _forgeButton(),
              _Workspaces(),
              const SizedBox(width: 6),
              Flexible(child: _Taskbar(compact: true)),
            ]),
          ),
          centre: _Capsule(name: 'centre', child: _Clock()),
          right: _Capsule(
            name: 'right',
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (ShellState.instance.config?.panel.showSystemStats ?? true) _Stats(),
              _StatusIcons(),
              _shortcutsButton(),
              _powerButton(),
            ]),
          ),
        ),
      );

  Widget _pills() {
    final stats = ShellState.instance.config?.panel.showSystemStats ?? true;
    final windows = ShellState.instance.toplevels.any((t) => t.workspace == ShellState.instance.activeWorkspace);
    return _Edge(
      child: _ThreeWay(
        left: Row(mainAxisSize: MainAxisSize.min, children: [
          _Capsule(name: 'forge', child: _forgeButton(label: false)),
          const _Gap(),
          _Capsule(name: 'workspaces', child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: _Workspaces())),
          if (windows) ...[
            const _Gap(),
            Flexible(child: _Capsule(name: 'windows', child: _Taskbar(compact: true))),
          ],
        ]),
        centre: _Capsule(name: 'clock', child: _Clock()),
        right: Row(mainAxisSize: MainAxisSize.min, children: [
          if (stats) ...[_Capsule(name: 'stats', child: _Stats()), const _Gap()],
          _Capsule(name: 'status', child: _StatusIcons()),
          const _Gap(),
          _Capsule(name: 'power', child: Row(mainAxisSize: MainAxisSize.min, children: [_shortcutsButton(), _powerButton()])),
        ]),
      ),
    );
  }

  Widget _minimal() => _Edge(
        child: Center(
          child: _Capsule(
            name: 'strip',
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              _forgeButton(label: false),
              _Workspaces(),
              const SizedBox(width: 4),
              _Clock(compact: true),
              _StatusIcons(),
            ]),
          ),
        ),
      );
}

Widget _forgeButton({bool label = true}) {
  final s = ShellState.instance;
  return HoverButton(
    tooltip: 'Start menu',
    selected: s.popup == Popup.start,
    onTap: () => s.toggle(Popup.start),
    onSecondaryTap: () => s.toggle(Popup.shortcuts),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      SparkMark(width: 24, height: 22, open: s.popup == Popup.start),
      if (label) ...[
        const SizedBox(width: 6),
        const Text('Forge', style: TextStyle(fontWeight: FontWeight.w600)),
      ],
    ]),
  );
}

Widget _shortcutsButton() {
  final s = ShellState.instance;
  return HoverButton(
    tooltip: 'Shortcut panel (Super+K)',
    selected: s.popup == Popup.shortcuts,
    onTap: () => s.toggle(Popup.shortcuts),
    child: const Icon(Icons.apps_rounded),
  );
}

Widget _powerButton() => HoverButton(
      tooltip: 'Power',
      onTap: () => ShellState.instance.toggle(Popup.power),
      child: const Icon(Icons.power_settings_new_rounded),
    );

/// The space the floating styles keep from the screen edges.
class _Edge extends StatelessWidget {
  const _Edge({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    // Room for the 26 px buttons, up to 5 px above and below.
    final v = ((h - 26) / 2).clamp(1.0, 5.0);
    return Padding(padding: EdgeInsets.fromLTRB(8, v, 8, v), child: child);
  }
}

/// Left, a truly centred middle, right (Waybar's modules-left/center/right).
class _ThreeWay extends StatelessWidget {
  const _ThreeWay({required this.left, required this.centre, required this.right});
  final Widget left, centre, right;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Align(alignment: Alignment.centerLeft, child: left)),
        const SizedBox(width: 8),
        centre,
        const SizedBox(width: 8),
        Expanded(child: Align(alignment: Alignment.centerRight, child: right)),
      ]);
}

class _Gap extends StatelessWidget {
  const _Gap();
  @override
  Widget build(BuildContext context) => const SizedBox(width: 6);
}

/// One capsule of the panel: where hearth-comp draws a glass capsule (radius
/// half its height).
class _Capsule extends StatelessWidget {
  _Capsule({required this.name, required this.child, this.expand = false}) : super(key: keys.putIfAbsent(name, GlobalKey.new));
  final String name;
  final Widget child;
  final bool expand;

  static final keys = <String, GlobalKey>{};

  /// The capsules this frame built (classic builds none).
  static final used = <String>{};

  /// Tells the runner (and so hearth-comp) where this frame's capsules are.
  static void report() {
    final rects = <Rect>[];
    for (final n in used) {
      final box = keys[n]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      rects.add(box.localToGlobal(Offset.zero) & box.size);
    }
    ShellState.instance.setPanelParts(rects, panelHeight().round());
  }

  @override
  Widget build(BuildContext context) {
    used.add(name);
    return Container(
      height: double.infinity,
      width: expand ? double.infinity : null,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      // widthFactor 1: as wide as the modules (a Container's own alignment
      // would fill the whole Expanded side of islands/pills).
      child: Center(widthFactor: expand ? null : 1, child: child),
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
  /// compact: icons only, as wide as they need (the capsule styles).
  const _Taskbar({this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final classic = (s.config?.panel.style ?? 'classic') == 'classic';
    final here = s.toplevels.where((t) => t.workspace == s.activeWorkspace).toList()..sort((a, b) => a.id.compareTo(b.id));
    final items = [
      for (final t in here)
        Padding(
          // In a capsule the bar is shorter by its margins.
          padding: EdgeInsets.symmetric(horizontal: 2, vertical: classic ? 4 : 0),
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
            child: Opacity(
              opacity: compact && t.minimized ? 0.5 : 1,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Waiting(
                  waiting: t.attention,
                  name: s.appFor(t)?.name ?? (t.boxed != null ? unknownName : t.appId),
                  dot: 8,
                  child: AppIcon(path: windowIcon(t, s.appFor(t)), name: windowName(t, s.appFor(t)), size: 18),
                ),
                if (!compact) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      t.title.isEmpty ? windowName(t, s.appFor(t)) : t.title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: t.minimized ? p.dimText : p.text),
                    ),
                  ),
                ],
              ]),
            ),
          ),
        ),
    ];
    if (compact) {
      return SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(mainAxisSize: MainAxisSize.min, children: items));
    }
    return ListView(scrollDirection: Axis.horizontal, children: items);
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
      tooltip: 'Open Quench · profile ${sys.thermal.profile}${sys.thermal.heldByGame ? ' (held by a game)' : ''}',
      onTap: () => s.runRole('thermal'),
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
    final status = HoverButton(
      tooltip: 'Quick settings (Super+A)',
      selected: s.popup == Popup.quickSettings,
      onTap: () => s.toggle(Popup.quickSettings),
      child: Row(children: [for (final i in icons) Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: i)]),
    );
    final focus = sys?.focus;
    final chip = focus == null
        ? null
        : HoverButton(
            key: const ValueKey('focus-chip'),
            tooltip: 'Focus: ${focusLine(focus)}',
            onTap: () {
              s.quickFocus = true;
              s.toggle(Popup.quickSettings);
            },
            child: FocusChip(f: focus, style: StillWater.of(s.palette), compact: MediaQuery.sizeOf(context).width < 1500),
          );
    if (!Access.instance.inUse) return chip == null ? status : Row(mainAxisSize: MainAxisSize.min, children: [chip, status]);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      ?chip,
      HoverButton(
        key: const ValueKey('in-use'),
        tooltip: inUseTip(),
        onTap: () => s.toggle(Popup.inUse),
        child: InUseDot(color: s.palette.accent),
      ),
      status,
    ]);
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
  /// compact: the time only (the minimal style).
  const _Clock({this.compact = false});
  final bool compact;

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
      tooltip: 'Calendar',
      selected: s.popup == Popup.calendar,
      onTap: () => s.toggle(Popup.calendar),
      child: Row(children: [
        if (!widget.compact)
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
