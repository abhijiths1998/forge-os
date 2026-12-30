// The Live page: a moving wallpaper (forge-livewall). A still picture of each
// of Forge's shaders (or a video of yours), on and off, where the sun is
// taken to be, when it pauses, and what it costs right now.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'engine.dart';

/// What the page asks of the system; a test stands in for it.
class LiveApi {
  const LiveApi();

  Future<LiveState> state() => Engine.live();
  Future<String?> set(String source) => Engine.setLive(source);
  Future<String?> settings(Map<String, String> kv) => Engine.liveSettings(kv);
  Future<LivePlace?> place() => Engine.livePlace();
  Future<File?> preview(String shader) => Engine.livePreview(shader);

  /// This computer's tier (apps/forge-tier), if it has been told.
  int? tier() {
    try {
      final file = Platform.environment['FORGE_TIER_FILE'] ?? '/etc/forge/tier.json';
      final m = RegExp(r'"tier"\s*:\s*(\d)').firstMatch(File(file).readAsStringSync());
      return m == null ? null : int.parse(m.group(1)!);
    } on FileSystemException {
      return null;
    }
  }
}

/// "still-valley" as "Still valley".
String liveName(String source) {
  final name = source.split('/').last.replaceAll('-', ' ');
  return name.isEmpty ? name : name[0].toUpperCase() + name.substring(1);
}

class LivePage extends StatefulWidget {
  const LivePage({super.key, required this.palette, this.api = const LiveApi()});

  final ForgePalette palette;
  final LiveApi api;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  /// The one the switch turns on when none has been picked.
  static const _first = 'still-valley';

  LiveState _state = const LiveState();
  LivePlace? _place;
  final Map<String, File> _previews = {};
  String? _last;
  String _status = '';
  String _cost = '';
  bool _byHand = false;
  Timer? _costTimer;
  (int, int)? _lastTicks; // pid, cpu ticks
  final _video = TextEditingController();
  final _where = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load().then((_) => _loadPreviews());
    _loadPlace();
    _costTimer = Timer.periodic(const Duration(seconds: 2), (_) => _measure());
  }

  @override
  void dispose() {
    _costTimer?.cancel();
    _video.dispose();
    _where.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final state = await widget.api.state();
    if (!mounted) return;
    setState(() {
      _state = state;
      if (state.now != 'off') _last = state.now;
    });
  }

  Future<void> _loadPlace() async {
    final place = await widget.api.place();
    if (!mounted || place == null) return;
    setState(() {
      _place = place;
      _byHand = place.byHand;
      _where.text = '${place.lat}, ${place.lon}';
    });
  }

  /// One at a time: each is a moment's work for the graphics card.
  Future<void> _loadPreviews() async {
    for (final s in _state.shaders) {
      final file = await widget.api.preview(s);
      if (!mounted) return;
      if (file == null) continue;
      await FileImage(file).evict();
      if (mounted) setState(() => _previews[s] = file);
    }
  }

  /// forge-livewall's CPU (from /proc) and GPU (nvidia-smi pmon) use.
  Future<void> _measure() async {
    if (_state.now == 'off') {
      if (_cost.isNotEmpty && mounted) setState(() => _cost = '');
      return;
    }
    int? pid;
    for (final d in Directory('/proc').listSync().whereType<Directory>()) {
      final n = int.tryParse(d.path.split('/').last);
      if (n == null) continue;
      try {
        if (File('${d.path}/comm').readAsStringSync().trim() == 'forge-livewall') {
          pid = n;
          break;
        }
      } on FileSystemException {
        // It ended meanwhile.
      }
    }
    if (pid == null) {
      // Perhaps it has just given up: ask why.
      await _load();
      if (mounted) setState(() => _cost = 'not running');
      return;
    }
    var cpu = '';
    try {
      final stat = File('/proc/$pid/stat').readAsStringSync().split(') ').last.split(' ');
      final ticks = int.parse(stat[11]) + int.parse(stat[12]);
      if (_lastTicks != null && _lastTicks!.$1 == pid) {
        cpu = 'CPU ${((ticks - _lastTicks!.$2) / 2).toStringAsFixed(1)}%'; // 100 ticks/s over 2 s
      }
      _lastTicks = (pid, ticks);
    } on FileSystemException {
      return;
    }
    var gpu = '';
    try {
      final r = await Process.run('nvidia-smi', ['pmon', '-c', '1', '-s', 'u']);
      final line = (r.stdout as String).split('\n').where((l) => l.trim().split(RegExp(r'\s+')).elementAtOrNull(1) == '$pid').firstOrNull;
      final sm = line?.trim().split(RegExp(r'\s+')).elementAtOrNull(3);
      if (sm != null) gpu = ' · GPU ${sm == '-' ? '0' : sm}%';
    } on ProcessException {
      // Not an NVIDIA card.
    }
    if (mounted) setState(() => _cost = '$cpu$gpu');
  }

  Future<void> _set(String source) async {
    if (source.isEmpty) return;
    setState(() => _status = source == 'off' ? 'Turning it off…' : 'Starting ${liveName(source)}…');
    final err = await widget.api.set(source);
    if (!mounted) return;
    setState(() => _status = err ?? (source == 'off' ? 'Off: your still wallpaper is back' : ''));
    await _load();
  }

  Future<void> _setting(String k, String v) async {
    setState(() => _state = LiveState(now: _state.now, settings: {..._state.settings, k: v}, shaders: _state.shaders, status: _state.status));
    final err = await widget.api.settings({k: v});
    if (mounted && err != null) setState(() => _status = err);
  }

  Future<void> _setPlace(String v) async {
    setState(() => _status = '');
    final err = await widget.api.settings({'place': v.replaceAll(' ', '')});
    if (!mounted) return;
    if (err != null) {
      setState(() => _status = err);
      return;
    }
    await _loadPlace();
    // The pictures are of the old place's sky.
    for (final f in _previews.values) {
      try {
        f.deleteSync();
      } on FileSystemException {
        // Already gone.
      }
    }
    await _loadPreviews();
  }

  ForgePalette get p => widget.palette;

  TextStyle get _small => TextStyle(color: p.dimText, fontSize: 12);

  Widget _row(String label, Widget control, {String? hint}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
              if (hint != null) Text(hint, style: _small),
            ]),
          ),
          const SizedBox(width: 12),
          control,
        ]),
      );

  Widget _toggle(String label, String k) => _row(
        label,
        Switch(value: _state.settings[k] == 'on', onChanged: (v) => _setting(k, v ? 'on' : 'off')),
      );

  Widget _card(String shader) {
    final chosen = _state.now == shader;
    final picture = _previews[shader];
    return SizedBox(
      width: 146,
      child: Semantics(
        button: true,
        selected: chosen,
        child: GlassCard(
          palette: p,
          selected: chosen,
          padding: const EdgeInsets.all(6),
          onTap: () => _set(shader),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: picture == null
                    ? ColoredBox(color: p.hover, child: Icon(Icons.landscape_rounded, color: p.dimText))
                    : Image.file(picture, key: ValueKey(picture.path), fit: BoxFit.cover, gaplessPlayback: true),
              ),
            ),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: Text(liveName(shader), style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w600))),
              if (chosen) Icon(Icons.check_circle_rounded, size: 16, color: p.accent),
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final on = _state.now != 'off';
    final s = _state.settings;
    final tier = widget.api.tier();
    // Still Valley first: it is the one with your own sky.
    final shaders = [..._state.shaders]..sort((a, b) => a == _first ? -1 : (b == _first ? 1 : a.compareTo(b)));
    final line = on
        ? [liveName(_state.now), if (_cost.isNotEmpty) _cost].join(' · ')
        : 'Off. A moving picture behind your windows; its colours come from a still frame of it.';
    return ListView(padding: const EdgeInsets.fromLTRB(28, 22, 28, 28), children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Live wallpaper', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text)),
            Text(line, style: TextStyle(fontSize: 13, color: p.dimText)),
          ]),
        ),
        Switch(
          value: on,
          onChanged: shaders.isEmpty && _last == null
              ? null
              : (v) => _set(v ? (_last ?? (shaders.contains(_first) ? _first : shaders.first)) : 'off'),
        ),
      ]),
      if (_state.status != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Not drawing: ${_state.status}.', style: TextStyle(color: p.negative, fontSize: 13)),
        ),
      if (tier != null && tier <= 2)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('This computer is modest (tier $tier): a still wallpaper keeps it quicker and lasts longer on battery.', style: _small),
        ),
      const SizedBox(height: 14),
      Wrap(spacing: 10, runSpacing: 10, children: [for (final n in shaders) _card(n)]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: TextField(
            controller: _video,
            style: TextStyle(color: p.text, fontSize: 13),
            decoration: const InputDecoration(isDense: true, hintText: 'Or a video of yours: /path/to/video.mp4 (needs mpv)'),
            onSubmitted: (v) => _set(v.trim()),
          ),
        ),
        const SizedBox(width: 8),
        PillButton(palette: p, label: 'Play', icon: Icons.play_arrow_rounded, onTap: () => _set(_video.text.trim())),
      ]),
      SectionLabel('Sun and moon', palette: p),
      _row(
        'Place',
        Segmented<bool>(
          palette: p,
          options: const {false: 'Time zone', true: 'By hand'},
          value: _byHand,
          onChanged: (v) {
            setState(() => _byHand = v);
            if (!v) _setPlace('auto');
          },
        ),
        hint: _place == null
            ? 'Where the sun is taken to be; nothing is looked up online'
            : '${_place!.lat}, ${_place!.lon} · ${_place!.byHand ? 'set by you' : _place!.from}; nothing is looked up online',
      ),
      if (_byHand)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _where,
                style: TextStyle(color: p.text, fontSize: 13),
                decoration: const InputDecoration(isDense: true, hintText: 'Latitude, longitude: 12.97, 77.59'),
                onSubmitted: _setPlace,
              ),
            ),
            const SizedBox(width: 8),
            PillButton(palette: p, label: 'Use', onTap: () => _setPlace(_where.text)),
          ]),
        ),
      SectionLabel('Pause it when', palette: p),
      // Two columns where there is room, so that it all fits on one screen.
      LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 620;
        final width = wide ? (box.maxWidth - 36) / 2 : box.maxWidth;
        return Wrap(spacing: 36, children: [
          for (final (label, k) in [
            ('A full-screen window covers it', 'fullscreen'),
            ('A game is running', 'games'),
            ('The battery is below ${s['battery_below'] ?? '20'}%', 'low_battery'),
            ('On battery at all', 'battery'),
            ('Power saver is on', 'low_power'),
          ])
            SizedBox(width: width, child: _toggle(label, k)),
        ]);
      }),
      SectionLabel('Smoothness', palette: p),
      _row(
        'Frames a second',
        Segmented<String>(
          palette: p,
          options: const {'15': '15', '30': '30', '60': '60'},
          value: const {'15', '30', '60'}.contains(s['fps']) ? s['fps']! : '30',
          onChanged: (v) => _setting('fps', v),
        ),
        hint: 'Still Valley keeps to 15; more costs more. It never draws while locked or with the screen off.',
      ),
      if (_status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 16), child: Text(_status, style: TextStyle(color: p.dimText))),
    ]);
  }
}
