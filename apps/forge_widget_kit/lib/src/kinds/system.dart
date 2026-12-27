// System widgets: the monitor (graphs or rings), thermals, storage, and
// battery & power. All from hearth-daemon, except disk usage (df).

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../kit.dart';
import '../store.dart';

void _openThermal(WidgetSpec _) => WidgetData.instance.openRole('thermal');

final systemKind = WidgetKind(
  id: 'system',
  name: 'System monitor',
  description: 'CPU, memory, GPU and temperature, live',
  icon: Icons.monitor_heart_rounded,
  group: 'System',
  size: const Size(360, 232),
  min: const Size(220, 120),
  options: const [
    WidgetOption.choice('style', 'Style', 'graphs', {'graphs': 'Graphs', 'rings': 'Rings'}),
    WidgetOption.toggle('gpu', 'GPU', true),
    WidgetOption.toggle('temp', 'Temperature', true),
  ],
  onTap: _openThermal,
  build: (context, spec, place) => ListenableBuilder(
    listenable: WidgetData.instance.readings(place),
    builder: (context, _) => spec.opt('style', 'graphs') == 'rings' ? _Rings(spec: spec) : _Graphs(spec: spec),
  ),
);

class _Graphs extends StatelessWidget {
  const _Graphs({required this.spec});
  final WidgetSpec spec;

  @override
  Widget build(BuildContext context) {
    final d = WidgetData.instance;
    final p = d.palette;
    final st = d.system;
    final h = d.history;
    if (st == null) return const _Waiting();
    final th = d.thermal ?? const ThermalSample();
    final t = th.cpuTemp;
    final rows = <Widget Function(bool)>[
      (short) => _row(short, 'CPU', '${st.cpuPercent.round()}%', '${(st.cpuMhz / 1000).toStringAsFixed(1)} GHz', h.cpu, heat(p, st.cpuPercent, warm: 60, hot: 90)),
      (short) => _row(short, 'Memory', '${(st.memUsedMb * 100 / (st.memTotalMb == 0 ? 1 : st.memTotalMb)).round()}%', '${mb(st.memUsedMb)} of ${mb(st.memTotalMb)}', h.mem, p.accent),
      if (spec.opt('gpu', true) && st.gpuPercent != null)
        (short) => _row(short, 'GPU', '${st.gpuPercent}%', [if (st.gpuMemUsedMb != null) mb(st.gpuMemUsedMb!), if (st.gpuPowerW != null) '${st.gpuPowerW!.round()} W'].join(' · '), h.gpu, heat(p, st.gpuPercent!.toDouble(), warm: 60, hot: 90)),
      if (spec.opt('temp', true) && t != null) (short) => _row(short, 'Temp', '${t.round()}°', th.gpuTemp != null ? 'GPU ${th.gpuTemp!.round()}°' : '', h.cpuTemp, heat(p, t), max: 105),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      WidgetHeader(icon: Icons.monitor_heart_rounded, title: 'System', trailing: Text('up ${duration(st.uptimeSecs)} · load ${st.load1.toStringAsFixed(2)}', style: const TextStyle(fontFeatures: tabular))),
      const SizedBox(height: 8),
      // A small card drops the second lines first, then whole rows.
      Expanded(
        child: LayoutBuilder(builder: (context, c) {
          final short = c.maxHeight / rows.length < 40;
          final fit = short ? (c.maxHeight / 20).floor().clamp(1, rows.length) : rows.length;
          return Column(children: [for (final r in rows.take(fit)) Expanded(child: r(short))]);
        }),
      ),
    ]);
  }

  Widget _row(bool short, String label, String value, String detail, List<double> series, Color color, {double max = 100}) {
    final p = WidgetData.instance.palette;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: short ? 0 : 3),
      child: Row(children: [
        SizedBox(
          width: 96,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
            Row(children: [
              Text(label, style: TextStyle(fontSize: 11, color: p.text)),
              const Spacer(),
              Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFeatures: tabular)),
            ]),
            if (!short && detail.isNotEmpty) Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: p.text, fontFeatures: tabular)),
          ]),
        ),
        const SizedBox(width: 12),
        Expanded(child: Sparkline(values: series, color: color, max: max, capacity: WidgetData.instance.history.capacity)),
      ]),
    );
  }
}

class _Rings extends StatelessWidget {
  const _Rings({required this.spec});
  final WidgetSpec spec;

  @override
  Widget build(BuildContext context) {
    final d = WidgetData.instance;
    final p = d.palette;
    final st = d.system;
    if (st == null) return const _Waiting();
    final t = d.thermal?.cpuTemp;
    final memPct = st.memTotalMb == 0 ? 0.0 : st.memUsedMb * 100 / st.memTotalMb;
    final rings = [
      ('CPU', st.cpuPercent, '${st.cpuPercent.round()}%', heat(p, st.cpuPercent, warm: 60, hot: 90)),
      ('RAM', memPct, '${memPct.round()}%', p.accent),
      if (spec.opt('gpu', true) && st.gpuPercent != null) ('GPU', st.gpuPercent!.toDouble(), '${st.gpuPercent}%', heat(p, st.gpuPercent!.toDouble(), warm: 60, hot: 90)),
      if (spec.opt('temp', true) && t != null) ('TEMP', t, '${t.round()}°', heat(p, t)),
    ];
    return LayoutBuilder(builder: (context, c) {
      final size = ((c.maxWidth - 12 * (rings.length - 1)) / rings.length).clamp(30.0, (c.maxHeight - 18).clamp(40.0, 110.0));
      return Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        for (final (label, v, text, color) in rings)
          Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Ring(
              value: v / (label == 'TEMP' ? 105 : 100),
              color: color,
              size: size,
              stroke: size / 11,
              child: Text(text, style: TextStyle(fontSize: size * 0.22, fontWeight: FontWeight.w600, fontFeatures: tabular)),
            ),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontSize: 10, letterSpacing: 1.1, color: p.text)),
          ]),
      ]);
    });
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting();
  @override
  Widget build(BuildContext context) => Center(child: Text('Waiting for hearth-daemon…', style: TextStyle(color: WidgetData.instance.palette.text)));
}

// ---- thermals ---------------------------------------------------------------------

final thermalKind = WidgetKind(
  id: 'thermal',
  name: 'Thermals',
  description: 'Temperatures, fans and the thermal profile',
  icon: Icons.thermostat_rounded,
  group: 'System',
  size: const Size(340, 170),
  min: const Size(240, 130),
  build: (context, spec, place) => const _Thermal(),
);

class _Thermal extends StatelessWidget {
  const _Thermal();

  @override
  Widget build(BuildContext context) {
    final s = WidgetData.instance;
    final p = s.palette;
    final th = s.thermal;
    if (th == null) return const _Waiting();
    Widget temp(String label, double? v) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(fontSize: 11, color: p.text)),
            Text(v == null ? '–' : '${v.round()}°', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w300, color: v == null ? p.text : heat(p, v), fontFeatures: tabular)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      WidgetHeader(
        icon: Icons.thermostat_rounded,
        title: 'Thermals',
        trailing: th.heldByGame ? const Text('held by a game') : (th.fansRpm.isEmpty ? null : Text(th.fansRpm.map((f) => '$f rpm').join(' · '), style: const TextStyle(fontFeatures: tabular))),
      ),
      const SizedBox(height: 6),
      Expanded(child: Row(children: [temp('CPU', th.cpuTemp), temp('GPU', th.gpuTemp)])),
      if (th.available && th.profiles.isNotEmpty)
        _Chips(
          options: th.profiles,
          selected: th.profile,
          enabled: !th.heldByGame,
          onSelect: s.setThermalProfile,
        ),
    ]);
  }
}

/// A row of small choice chips (profiles).
class _Chips extends StatelessWidget {
  const _Chips({required this.options, required this.selected, required this.onSelect, this.enabled = true});
  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelect;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final p = WidgetData.instance.palette;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final o in options)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: GestureDetector(
              onTap: enabled && o != selected ? () => onSelect(o) : null,
              child: MouseRegion(
                cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: o == selected ? p.accent.withValues(alpha: 0.85) : p.text.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(_title(o), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: o == selected ? p.onAccent : p.text)),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  static String _title(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).replaceAll('-', ' ');
}

// ---- storage ------------------------------------------------------------------------

final storageKind = WidgetKind(
  id: 'storage',
  name: 'Storage',
  description: 'How full each drive is',
  icon: Icons.storage_rounded,
  group: 'System',
  size: const Size(340, 150),
  min: const Size(220, 100),
  build: (context, spec, place) => const _Storage(),
);

class _Mount {
  _Mount(this.target, this.size, this.used);
  final String target;
  final int size, used;
}

/// df, every 5 minutes, shared by every storage widget.
class _Disks {
  static final mounts = ValueNotifier<List<_Mount>>([]);
  static Timer? _timer;
  static int _users = 0;

  static void hold() {
    if (_users++ == 0) {
      _read();
      _timer = Timer.periodic(const Duration(minutes: 5), (_) => _read());
    }
  }

  static void release() {
    if (--_users == 0) _timer?.cancel();
  }

  static Future<void> _read() async {
    try {
      final r = await Process.run('df', ['-B1', '--output=source,target,size,used', '-x', 'tmpfs', '-x', 'devtmpfs', '-x', 'efivarfs', '-x', 'overlay', '-x', 'squashfs']);
      final seen = <String>{};
      final out = <_Mount>[];
      for (final line in (r.stdout as String).split('\n').skip(1)) {
        final f = line.trim().split(RegExp(r'\s+'));
        if (f.length < 4 || !f[0].startsWith('/dev/')) continue;
        // One line per device (btrfs subvolumes repeat it); skip /boot & co.
        if (!seen.add(f[0]) || f[1].startsWith('/boot') || f[1].startsWith('/efi')) continue;
        out.add(_Mount(f[1], int.tryParse(f[2]) ?? 0, int.tryParse(f[3]) ?? 0));
      }
      mounts.value = out;
    } catch (_) {}
  }
}

class _Storage extends StatefulWidget {
  const _Storage();
  @override
  State<_Storage> createState() => _StorageState();
}

class _StorageState extends State<_Storage> {
  @override
  void initState() {
    super.initState();
    _Disks.hold();
  }

  @override
  void dispose() {
    _Disks.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = WidgetData.instance.palette;
    return ValueListenableBuilder(
      valueListenable: _Disks.mounts,
      builder: (context, mounts, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const WidgetHeader(icon: Icons.storage_rounded, title: 'Storage'),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(padding: EdgeInsets.zero, children: [
            for (final m in mounts)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(m.target == '/' ? 'System' : m.target.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500))),
                    Text('${_gb(m.size - m.used)} free of ${_gb(m.size)}', style: TextStyle(fontSize: 11, color: p.text, fontFeatures: tabular)),
                  ]),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: m.size == 0 ? 0 : m.used / m.size,
                      minHeight: 5,
                      color: heat(p, m.size == 0 ? 0 : m.used * 100 / m.size, warm: 80, hot: 95),
                      backgroundColor: p.text.withValues(alpha: 0.1),
                    ),
                  ),
                ]),
              ),
          ]),
        ),
      ]),
    );
  }

  static String _gb(int bytes) {
    final g = bytes / (1 << 30);
    return g >= 1000 ? '${(g / 1024).toStringAsFixed(1)} TB' : '${g.round()} GB';
  }
}

// ---- battery & power ---------------------------------------------------------------------

final batteryKind = WidgetKind(
  id: 'battery',
  name: 'Battery & power',
  description: 'Charge, time left and the power profile',
  icon: Icons.battery_charging_full_rounded,
  group: 'System',
  size: const Size(320, 140),
  min: const Size(220, 110),
  build: (context, spec, place) => const _Battery(),
);

class _Battery extends StatelessWidget {
  const _Battery();

  @override
  Widget build(BuildContext context) {
    final s = WidgetData.instance;
    final p = s.palette;
    final b = s.battery;
    final pw = s.power;
    if (b == null || pw == null) return const _Waiting();
    final state = !b.available
        ? 'On mains power'
        : b.charging
            ? 'Charging${b.minutesLeft != null ? ' · full in ${duration(b.minutesLeft! * 60)}' : ''}'
            : b.plugged
                ? 'Plugged in'
                : b.minutesLeft != null
                    ? '${duration(b.minutesLeft! * 60)} left'
                    : 'On battery';
    final color = !b.available || b.charging || b.percent > 20 ? p.accent : p.negative;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: Row(children: [
          Ring(
            value: b.available ? b.percent / 100 : 1,
            color: color,
            size: 58,
            stroke: 5,
            child: Icon(b.charging || !b.available ? Icons.bolt_rounded : Icons.battery_std_rounded, size: 20, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
              if (b.available) Text('${b.percent}%', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w300, fontFeatures: tabular)),
              Text(state, style: TextStyle(fontSize: 12, color: p.text)),
            ]),
          ),
        ]),
      ),
      if (pw.available && pw.profiles.isNotEmpty)
        _Chips(options: pw.profiles, selected: pw.active, onSelect: s.setPowerProfile),
    ]);
  }
}
