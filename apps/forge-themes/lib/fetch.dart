// The Terminal & Fetch page: Forge Terminal's fetch screen (forge-fetch's
// preset and logo rotation) and whether new tabs show it
// (terminal.json fetchOnStart). The terminal's colours and opacity are on
// the Colours & Glass page, with the rest of the look.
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

class FetchPage extends StatefulWidget {
  const FetchPage({super.key, required this.palette});

  final ForgePalette palette;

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
          hint: 'Forge Terminal, before the prompt (not in the drop-down or splits)',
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
