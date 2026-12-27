// The Terminal & Fetch page: Meniscus's colour theme (its state file, as
// `meniscus theme NAME` writes it), its fetch screen (forge-fetch's preset
// and logo rotation) and whether new tabs show it (terminal.json
// fetchOnStart). The prompt's and editors' colours are on the Colours &
// Glass page, with the rest of the look.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'engine.dart';

File get _terminalJson => File('${ForgeTheme.currentFile.parent.path}/terminal.json');

/// terminal.json as a map (missing or broken: empty), and written back with
/// everything else in it kept.
Map<String, dynamic> _readTerminal() {
  try {
    return jsonDecode(_terminalJson.readAsStringSync()) as Map<String, dynamic>;
  } catch (_) {
    return {};
  }
}

void _writeTerminal(Map<String, dynamic> m) {
  _terminalJson.parent.createSync(recursive: true);
  _terminalJson.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
}

/// Meniscus's own themes: meniscus_themes in apps/meniscus/src/meniscus-gl.c.
const meniscusThemes = <String, List<Color>>{
  'reef': [Color(0xFF04252E), Color(0xFF0B7F86), Color(0xFFFF6848), Color(0xFFFFE6C8)],
  'ember': [Color(0xFF2B0611), Color(0xFFB3163B), Color(0xFFFF8324), Color(0xFFFFEAB5)],
  'glacier': [Color(0xFF062043), Color(0xFF2B78D0), Color(0xFF93D5EE), Color(0xFFFFFFFF)],
  'kelp': [Color(0xFF0B2513), Color(0xFF347F38), Color(0xFFD3E048), Color(0xFFFFF7CF)],
  'ink': [Color(0xFF080808), Color(0xFF4C4C4C), Color(0xFFB5B5B5), Color(0xFFFFFFFF)],
};

/// Meniscus's sixth theme, made from the accent as meniscus_set_forge_accent
/// does it.
List<Color> forgeThemeColours(Color accent) {
  final a = HSLColor.fromColor(accent);
  final sat = (a.saturation * 100).clamp(20.0, 90.0);
  Color hsl(double h, double s, double l) => HSLColor.fromAHSL(1, h % 360, s / 100, l / 100).toColor();
  return [
    hsl(a.hue, sat.clamp(0, 55), 10),
    hsl(a.hue, sat, 44),
    hsl(a.hue + 38, (sat + 10).clamp(0, 95), 66),
    hsl(a.hue + 24, (sat * 0.55).clamp(0, 60), 92),
  ];
}

/// $XDG_STATE_HOME/forge/meniscus.json: {"theme", "logo"}.
File meniscusStateFile() {
  final x = Platform.environment['XDG_STATE_HOME'];
  final base = x != null && x.startsWith('/') ? x : '${Platform.environment['HOME']}/.local/state';
  return File('$base/forge/meniscus.json');
}

Map<String, dynamic> _readState(File f) {
  try {
    return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  } catch (_) {
    return {};
  }
}

/// The theme Meniscus would use: reef when the file says nothing usable.
String readMeniscusTheme(File f) {
  final t = _readState(f)['theme'];
  return t is String && (t == 'forge' || meniscusThemes.containsKey(t)) ? t : 'reef';
}

/// Replaces the file in one step (Meniscus watches it), keeping the logo and
/// anything else in it.
void writeMeniscusTheme(File f, String theme) {
  f.parent.createSync(recursive: true);
  final tmp = File('${f.path}.$pid.tmp');
  tmp.writeAsStringSync('${jsonEncode(_readState(f)..['theme'] = theme)}\n', flush: true);
  tmp.renameSync(f.path);
}

/// The six discs that used to sit in Meniscus's bottom pill.
class TerminalColours extends StatefulWidget {
  const TerminalColours({super.key, required this.palette, required this.stateFile});

  final ForgePalette palette;
  final File stateFile;

  @override
  State<TerminalColours> createState() => _TerminalColoursState();
}

class _TerminalColoursState extends State<TerminalColours> {
  late String _theme = readMeniscusTheme(widget.stateFile);
  StreamSubscription<FileSystemEvent>? _watch;
  String? _focused;
  String? _error;

  @override
  void initState() {
    super.initState();
    // `meniscus theme X` while the page is open.
    try {
      final dir = widget.stateFile.parent..createSync(recursive: true);
      _watch = dir.watch().listen((_) {
        final now = readMeniscusTheme(widget.stateFile);
        if (mounted && now != _theme) setState(() => _theme = now);
      });
    } on FileSystemException {
      // Nowhere to watch: choosing still reports why it can't save.
    }
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  void _pick(String name) {
    try {
      writeMeniscusTheme(widget.stateFile, name);
      setState(() {
        _theme = name;
        _error = null;
      });
    } on FileSystemException catch (e) {
      setState(() => _error = 'Could not save: ${e.osError?.message ?? e.message}');
    }
  }

  Widget _disc(String name, List<Color> c) {
    final p = widget.palette;
    final chosen = name == _theme;
    return Semantics(
      button: true,
      selected: chosen,
      inMutuallyExclusiveGroup: true,
      label: '$name terminal colours',
      hint: name == 'forge' ? 'Follows your accent colour' : null,
      excludeSemantics: true,
      onTap: () => _pick(name),
      child: InkWell(
        key: ValueKey('terminal-theme-$name'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => _pick(name),
        onFocusChange: (on) => setState(() => _focused = on ? name : (_focused == name ? null : _focused)),
        child: Container(
          width: 68,
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: _focused == name ? p.selected : null,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 44,
              height: 44,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: chosen ? p.text : Colors.transparent, width: 2),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white.withValues(alpha: 0.48)),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: c,
                    stops: const [0.08, 0.4, 0.7, 1],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(name,
                style: TextStyle(
                    color: chosen ? p.text : p.dimText,
                    fontSize: 12,
                    fontWeight: chosen ? FontWeight.w700 : FontWeight.w400)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final forge = forgeThemeColours(p.theme.accent);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionLabel('Terminal colours', palette: p),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in meniscusThemes.entries) _disc(e.key, e.value),
          _disc('forge', forge),
        ]),
        const SizedBox(height: 6),
        Text(_error ?? 'Meniscus\'s glass and text. forge: Follows your accent colour',
            style: TextStyle(color: p.dimText, fontSize: 12)),
      ]),
    );
  }
}

class FetchPage extends StatefulWidget {
  const FetchPage({super.key, required this.palette, this.stateFile});

  final ForgePalette palette;

  /// Meniscus's state file; tests give their own.
  final File? stateFile;

  @override
  State<FetchPage> createState() => _FetchPageState();
}

class _FetchPageState extends State<FetchPage> {
  List<String> _presets = [];
  String? _preset;
  String? _mode;
  List<String> _logos = [];
  bool _onStart = true;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (presets, preset) = await Engine.fetchPresets();
    final (mode, logos) = await Engine.fetchLogos();
    if (!mounted) return;
    setState(() {
      _presets = presets;
      _preset = preset;
      _mode = mode;
      _logos = logos;
      _onStart = _readTerminal()['fetchOnStart'] != false;
      _loaded = true;
    });
  }

  Future<void> _setMode(String m) async {
    setState(() => _mode = m);
    await Engine.setLogoMode(m);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final fixed = _mode != null && _mode!.startsWith('fixed:') ? _mode!.substring(6) : null;
    Widget row(String label, Widget control, {String? hint}) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 10),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                if (hint != null) Text(hint, style: TextStyle(color: p.dimText, fontSize: 12)),
              ]),
            ),
            control,
          ]),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(4, 22, 4, 28), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
        child: Text('Terminal & Fetch', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text)),
      ),
      TerminalColours(palette: p, stateFile: widget.stateFile ?? meniscusStateFile()),
      if (!_loaded)
        Padding(padding: const EdgeInsets.all(24), child: Text('Asking forge-fetch…', style: TextStyle(color: p.dimText)))
      else if (_presets.isEmpty)
        Padding(
            padding: const EdgeInsets.all(24),
            child: Text('forge-fetch isn\'t installed (it comes with ForgeDE).', style: TextStyle(color: p.dimText)))
      else ...[
        Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: SectionLabel('The fetch screen', palette: p)),
        row(
          'Show it in new tabs',
          Switch(
            value: _onStart,
            onChanged: (v) {
              setState(() => _onStart = v);
              _writeTerminal(_readTerminal()..['fetchOnStart'] = v);
            },
          ),
          hint: 'Meniscus, before the prompt (not in the drop-down)',
        ),
        row(
          'Layout',
          Segmented<String>(
            palette: p,
            options: {for (final n in _presets) n: n[0].toUpperCase() + n.substring(1)},
            value: _preset ?? 'glass',
            onChanged: (v) {
              setState(() => _preset = v);
              Engine.setFetchPreset(v);
            },
          ),
          hint: 'Glass: boxes beside the logo. Minimal: six lines. Ascii: a text emblem',
        ),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: SectionLabel('The logo', palette: p)),
        row(
          'Which comes next',
          Segmented<String>(
            palette: p,
            options: const {'sequence': 'In turn', 'random': 'Random', 'match': 'Match the accent', 'fixed': 'Always one'},
            value: fixed != null ? 'fixed' : (_mode ?? 'sequence'),
            onChanged: (v) => _setMode(v == 'fixed' ? 'fixed:${fixed ?? (_logos.isEmpty ? 'forge' : _logos.first)}' : v),
          ),
          hint: 'The Forge cast and your own pictures in ~/.local/share/forge/logos',
        ),
        if (fixed != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final l in _logos)
                ChoiceChip(label: Text(l), selected: l == fixed, onSelected: (_) => _setMode('fixed:$l')),
            ]),
          ),
      ],
    ]);
  }
}
