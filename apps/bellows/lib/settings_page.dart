// The settings window: language, model (with the only download there is),
// when to stop, and the tidying rules. Saved as they change.
import 'dart:io';

// As every Forge app: material_ui isn't used here yet.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'config.dart';
import 'models.dart';
import 'whisper.dart';

const languages = {
  'auto': 'Detect automatically', 'en': 'English', 'hi': 'Hindi', 'te': 'Telugu', 'ta': 'Tamil', 'kn': 'Kannada',
  'ml': 'Malayalam', 'bn': 'Bengali', 'mr': 'Marathi', 'ur': 'Urdu', 'es': 'Spanish', 'fr': 'French', 'de': 'German',
  'it': 'Italian', 'pt': 'Portuguese', 'nl': 'Dutch', 'ru': 'Russian', 'uk': 'Ukrainian', 'pl': 'Polish',
  'tr': 'Turkish', 'ar': 'Arabic', 'fa': 'Persian', 'zh': 'Chinese', 'ja': 'Japanese', 'ko': 'Korean',
  'vi': 'Vietnamese', 'th': 'Thai', 'id': 'Indonesian', 'sv': 'Swedish', 'el': 'Greek', //
};

class SettingsApp extends StatefulWidget {
  const SettingsApp({super.key});

  @override
  State<SettingsApp> createState() => _SettingsAppState();
}

class _SettingsAppState extends State<SettingsApp> {
  ForgePalette palette = ForgePalette.current();

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Bellows',
        theme: palette.materialTheme(),
        color: Colors.transparent,
        home: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => exit(0)},
          child: Focus(autofocus: true, child: SettingsPage(palette: palette)),
        ),
      );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.palette});

  final ForgePalette palette;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Settings s = Settings.load();
  Model? _loading;
  double _progress = 0;
  String? _failed;

  void _set(Settings next) {
    setState(() => s = next);
    try {
      s.save();
    } catch (_) {
      setState(() => _failed = "Couldn't save the settings");
    }
  }

  Future<void> _get(Model m) async {
    setState(() {
      _loading = m;
      _progress = 0;
      _failed = null;
    });
    try {
      // The voice finder comes along (under 1 MB).
      if (findModel(vadModel) == null) await download(vadModel, ownModels, (_) {});
      await download(m, ownModels, (p) {
        if (mounted) setState(() => _progress = p);
      });
    } catch (e) {
      _failed = 'Download failed: ${e is HttpException || e is FileSystemException ? (e as dynamic).message : 'no connection'}';
    }
    if (mounted) setState(() => _loading = null);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final water = StillWater.of(p);
    final missing = Whisper().missing();

    Widget section(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(title, style: water.strong)),
            GlassCard(
                palette: p,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)),
          ]),
        );

    Widget toggle(String title, String note, bool value, ValueChanged<bool> changed) => SwitchListTile(
          dense: true,
          title: Text(title, style: water.body),
          subtitle: Text(note, style: water.small),
          value: value,
          onChanged: changed,
        );

    Widget slider(String title, String shown, double value, double min, double max, int steps, ValueChanged<double> changed) =>
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 6, 0),
          child: Row(children: [
            SizedBox(width: 190, child: Text(title, style: water.body)),
            Expanded(child: Slider(value: value, min: min, max: max, divisions: steps, label: shown, onChanged: changed)),
            SizedBox(width: 52, child: Text(shown, style: water.small.copyWith(fontFeatures: tabularFigures))),
          ]),
        );

    final chosen = pickModel(s.model, gpu: s.useGpu, have: (m) => findModel(m) != null);
    Widget model(Model m) {
      final have = findModel(m) != null;
      return ListTile(
        dense: true,
        enabled: have || _loading == null,
        selected: s.model == m.id,
        leading: Icon(s.model == m.id ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            color: s.model == m.id ? p.accent : water.dim),
        title: Text(m.name, style: water.body),
        subtitle: _loading == m
            ? Padding(padding: const EdgeInsets.only(top: 8, bottom: 4), child: LinearProgressIndicator(value: _progress))
            : Text('${m.note} · ${m.size}${have ? ' · on this computer' : ''}', style: water.small),
        trailing: have || _loading != null
            ? null
            : PillButton(palette: p, label: 'Download ${m.size}', icon: Icons.download_rounded, onTap: () => _get(m)),
        onTap: have ? () => _set(s.copyWith(model: m.id)) : null,
      );
    }

    return Scaffold(
      backgroundColor: p.window,
      body: Column(children: [
        WindowBar(palette: p, title: 'Bellows'),
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(28, 8, 28, 24), children: [
            Text('Press your shortcut, speak, and the words are typed where you are. '
                'Speech is recognised on this computer and never leaves it.', style: water.body),
            const SizedBox(height: 18),
            if (missing != null || _failed != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: GlassCard(
                  palette: p,
                  selected: true,
                  child: Text(
                      _failed ??
                          (missing == 'No speech model yet'
                              ? 'Bellows needs a speech model before it can listen. Download one below; nothing is fetched until you do.'
                              : '$missing. Install it to use Bellows.'),
                      style: water.body),
                ),
              ),
            section('Language', [
              Padding(
                padding: const EdgeInsets.all(10),
                child: DropdownButtonFormField<String>(
                  initialValue: languages.containsKey(s.language) ? s.language : 'auto',
                  decoration: const InputDecoration(labelText: 'Spoken language'),
                  items: [for (final e in languages.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => _set(s.copyWith(language: v)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Text('Naming your language is faster than detecting it when there is no graphics card.',
                    style: water.small),
              ),
            ]),
            section('Speech model', [
              ListTile(
                dense: true,
                selected: s.model == 'auto',
                leading: Icon(s.model == 'auto' ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: s.model == 'auto' ? p.accent : water.dim),
                title: Text('Automatic', style: water.body),
                subtitle: Text(chosen == null ? 'The best model that is here' : 'Now: ${chosen.name}', style: water.small),
                onTap: () => _set(s.copyWith(model: 'auto')),
              ),
              for (final m in models) model(m),
              toggle('Use the graphics card', 'Falls back to the processor when it is full or fails', s.useGpu,
                  (v) => _set(s.copyWith(useGpu: v))),
            ]),
            section('Stopping', [
              slider('Stop after silence of', '${s.silenceSeconds.toStringAsFixed(1)} s', s.silenceSeconds, 0.8, 6, 26,
                  (v) => _set(s.copyWith(silenceSeconds: (v * 10).round() / 10))),
              slider('Longest recording', '${s.maxSeconds} s', s.maxSeconds.toDouble(), 10, 180, 17,
                  (v) => _set(s.copyWith(maxSeconds: v.round()))),
            ]),
            section('Tidy', [
              toggle('Spoken punctuation', '“comma”, “full stop”, “question mark”, “new line”', s.spokenCommands,
                  (v) => _set(s.copyWith(spokenCommands: v))),
              toggle('Capital letters', 'At the start of sentences and lines', s.capitalise,
                  (v) => _set(s.copyWith(capitalise: v))),
            ]),
          ]),
        ),
      ]),
    );
  }
}
