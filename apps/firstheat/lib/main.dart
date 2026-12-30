// Firstheat: first-boot onboarding for Forge OS (Hearth).
//
// Shows first-boot choices (Flathub, codecs, optional extra apps, see
// setup.dart) plus the Keyboard Dojo tutorial that teaches the
// most important shortcuts through guided, interactive exercises.
//
// Flutter on forge_ui. The .desktop, PKGBUILD and README live next to this.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'setup.dart';

void main() {
  // What the computer's tier left out is not offered again, until it is there.
  final light = lightTier();
  runApp(WelcomeApp(
    groups: [for (final g in loadGroups()) if (g.id != 'ai' || !light || onPath('ollama')) g],
    assistant: onPath('mettle'),
    striker: onPath('striker'),
    voice: onPath('bellows'),
  ));
}

/// Mettle, on its own: it stays open after Welcome. False when it isn't there.
Future<bool> openMettle() async {
  try {
    await Process.start('mettle', const [], mode: ProcessStartMode.detached);
    return true;
  } on ProcessException {
    return false;
  }
}

class WelcomeApp extends StatelessWidget {
  const WelcomeApp(
      {super.key, this.runner = runProgram, this.groups = const [], this.mettle = openMettle, this.assistant = true, this.striker = true, this.voice = true});

  /// Whether Mettle, Striker and voice typing are installed.
  final bool assistant, striker, voice;
  final Future<bool> Function() mettle;
  final Runner runner;
  final List<Group> groups;

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.current();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Firstheat',
      color: Colors.transparent,
      theme: p.materialTheme(),
      home: WelcomeHome(runner: runner, groups: groups, mettle: mettle, assistant: assistant, striker: striker, voice: voice),
    );
  }
}

class WelcomeHome extends StatefulWidget {
  const WelcomeHome(
      {super.key, required this.runner, this.groups = const [], this.mettle = openMettle, this.assistant = true, this.striker = true, this.voice = true});
  final bool assistant, striker, voice;
  final Future<bool> Function() mettle;
  final Runner runner;
  final List<Group> groups;

  @override
  State<WelcomeHome> createState() => _WelcomeHomeState();
}

class _WelcomeHomeState extends State<WelcomeHome> {
  int _page = 0;
  // Kept here so that a setup goes on while the other tab is open.
  late final _setup = Setup(widget.runner, widget.groups)..start();

  @override
  void dispose() {
    _setup.dispose();
    super.dispose();
  }

  late final _pages = <(String, WidgetBuilder)>[
    ('Welcome', (_) => WelcomePage(setup: _setup, mettle: widget.mettle, assistant: widget.assistant)),
    ('Keyboard Dojo', (_) => SingleChildScrollView(child: DojoPage(striker: widget.striker, voice: widget.voice))),
  ];

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.current();
    return Material(
      color: p.window,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WindowBar(palette: p),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Welcome to Forge OS',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text),
                ),
                const SizedBox(height: 4),
                Text(
                  'First-boot choices and the Keyboard Dojo shortcut tutorial.',
                  style: TextStyle(fontSize: 13, color: p.dimText),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              itemCount: _pages.length,
              itemBuilder: (context, i) {
                final selected = _page == i;
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: GlassCard(
                    palette: p,
                    selected: selected,
                    radius: 10,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    onTap: () => setState(() => _page = i),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _pages[i].$1,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: p.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: _pages[_page].$2(context),
            ),
          ),
        ],
      ),
    );
  }
}

/// First-boot choices: Flathub, codecs, extra apps, the program groups and
/// the NVIDIA driver. What would happen, and how it went, stays in view.
class WelcomePage extends StatelessWidget {
  const WelcomePage({super.key, required this.setup, this.mettle = openMettle, this.assistant = true});
  final bool assistant;
  final Setup setup;
  final Future<bool> Function() mettle;

  static const _steps = {
    SetupStep.flathub: ('Enable Flathub', 'Adds Flathub for your account, so Bloomery also shows Flatpak apps.'),
    SetupStep.codecs: ('Install media codecs', 'Plays more kinds of video and audio.'),
    SetupStep.extras: (
      'Optional extra apps',
      'Text editor, archives, pictures, documents, calculator, disk partitions, passwords and keys.'
    ),
  };

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.current();
    return ListenableBuilder(
      listenable: setup,
      builder: (context, _) {
        final games = setup.groups.where((g) => g.id == gamingId).firstOrNull;
        final others = setup.groups.where((g) => g.id != gamingId).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _Scrolled(
                child: SettingsPage(
                  palette: p,
                  title: 'First-boot choices',
                  sub: 'Nothing changes until you press Finish setup.',
                  body: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (games != null) ...[
                        GlassCard(palette: p, child: _group(p, games, label: 'Everything for games')),
                        const SizedBox(height: 16),
                      ],
                      if (assistant) ...[
                        GlassCard(palette: p, child: _AssistantCard(open: mettle)),
                        const SizedBox(height: 16),
                      ],
                      if (setup.nvidia != null) ..._nvidia(p, setup.nvidia!),
                      for (final MapEntry(key: step, value: (label, desc)) in _steps.entries)
                        _padded(_row(p, step, label, desc)),
                      if (others.isNotEmpty) ...[
                        SectionLabel('More to add', palette: p),
                        for (final g in others) _padded(_group(p, g)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _footer(context, p),
          ],
        );
      },
    );
  }

  // In line with what is inside the card above.
  Widget _padded(Widget child) => Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: child);

  Widget _footer(BuildContext context, ForgePalette p) {
    var bytes = 0;
    for (final g in setup.groups) {
      if (setup.chosen[g.id]! && setup.state[g.id] != SetupState.done) bytes += setup.sizes[g.id]?.bytes ?? 0;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (setup.busy) ...[
          // A bar that never stops moving, unless motion is turned down.
          if (!MediaQuery.disableAnimationsOf(context)) ...[
            LinearProgressIndicator(color: p.accent, backgroundColor: p.hover),
            const SizedBox(height: 8),
          ],
          Text(
            setup.progress.isEmpty ? 'Working...' : setup.progress,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: p.dimText),
          ),
          const SizedBox(height: 12),
        ],
        if (setup.result != null) ...[
          Text(setup.result!, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 12),
        ],
        Row(
          children: [
            PillButton(
              palette: p,
              label: 'Finish setup',
              filled: true,
              onTap: setup.busy || setup.state.values.contains(SetupState.checking) ? null : setup.finish,
            ),
            if (bytes > 0 && !setup.busy) ...[
              const SizedBox(width: 12),
              Flexible(
                child: Text('About ${sizeText(bytes)} to download', style: TextStyle(fontSize: 12, color: p.dimText)),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _row(ForgePalette p, Object step, String label, String desc, {String done = 'Already set up', String? idle}) {
    final state = setup.state[step]!;
    final status = switch (state) {
      SetupState.checking => 'Checking...',
      SetupState.done => done,
      SetupState.working => 'Setting up...',
      SetupState.skipped || SetupState.failed => setup.note[step],
      SetupState.missing => idle,
    };
    return SettingToggle(
      palette: p,
      label: label,
      value: state == SetupState.done || setup.chosen[step]!,
      desc: desc,
      status: status,
      failed: state == SetupState.failed,
      onChanged: setup.busy || state == SetupState.done || state == SetupState.checking ? null : (v) => setup.choose(step, v),
    );
  }

  Widget _group(ForgePalette p, Group g, {String? label}) {
    final size = setup.sizes[g.id];
    final idle = !setup.sizes.containsKey(g.id)
        ? 'Asking for the download size...'
        : size == null
            ? 'Download size not known'
            : '${size.partly ? 'At least ' : ''}${sizeText(size.bytes)} to download';
    return _row(p, g.id, label ?? g.name, g.description, done: 'Installed', idle: idle);
  }

  List<Widget> _nvidia(ForgePalette p, Nvidia card) {
    if (!card.supported) {
      return [
        _padded(Text(
          '${card.name} is too old for NVIDIA\'s open driver. The open-source driver stays in use.',
          style: TextStyle(fontSize: 12, color: p.dimText),
        )),
      ];
    }
    if (!setup.state.containsKey(nvidiaKey)) return const [];
    return [
      _padded(_row(
        p,
        nvidiaKey,
        'NVIDIA driver',
        'For your ${card.name.replaceFirst('NVIDIA ', '')}: the version Forge has tested'
            '${card.tested.isEmpty ? '' : ', ${card.tested}'}. Asks for your password separately.',
        done: 'Installed. Restart to use it.',
      )),
    ];
  }
}

/// The assistant is set up in an app of its own; nothing here waits for it.
class _AssistantCard extends StatefulWidget {
  const _AssistantCard({required this.open});
  final Future<bool> Function() open;

  @override
  State<_AssistantCard> createState() => _AssistantCardState();
}

class _AssistantCardState extends State<_AssistantCard> {
  bool _missing = false;

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.current();
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('AI assistant', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.text)),
              const SizedBox(height: 2),
              Text(
                _missing
                    ? 'Mettle isn\'t installed.'
                    : 'Optional, and it runs only on this computer. Choose a model in Mettle.',
                style: TextStyle(fontSize: 12, color: p.dimText),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        PillButton(
          palette: p,
          label: 'Open Mettle',
          filled: false,
          onTap: () async {
            final ok = await widget.open();
            if (mounted) setState(() => _missing = !ok);
          },
        ),
      ],
    );
  }
}

/// Scrolls, with the bar always there when there is more than fits.
class _Scrolled extends StatefulWidget {
  const _Scrolled({required this.child});
  final Widget child;

  @override
  State<_Scrolled> createState() => _ScrolledState();
}

class _ScrolledState extends State<_Scrolled> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScrollConfiguration(
      // Only the one bar below, not the desktop's own as well.
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: Scrollbar(
        controller: _controller,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _controller,
          padding: const EdgeInsets.only(right: 12),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Keyboard Dojo: interactive shortcut tutorial.
class DojoPage extends StatefulWidget {
  const DojoPage({super.key, this.striker = true, this.voice = true});
  final bool striker, voice;

  @override
  State<DojoPage> createState() => _DojoPageState();
}

class _DojoPageState extends State<DojoPage> {
  int _lesson = 0;

  late final _lessons = <(String, String, String)>[
    ('Super + Space', 'Open Firesteel', 'Press Super + Space to open the command bar.'),
    ('Super + Q', 'Close a window', 'Press Super + Q to close the focused window.'),
    ('Super + E', 'Open Ingot', 'Press Super + E to open Ingot, your files.'),
    ('Super + Left / Right', 'Snap windows', 'Press Super + Left or Right to snap the window to a half.'),
    ('Super + 1..4', 'Switch workspaces', 'Press Super + 1 through 4 to switch workspaces.'),
    ('Alt + Tab', 'Switch windows', 'Hold Alt and press Tab to cycle windows.'),
    ('Super + K', 'Cheat sheet', 'Press Super + K to see every shortcut.'),
    ('Super + L', 'Lock', 'Press Super + L to lock the screen.'),
    ('Super + A', 'Quick settings', 'Press Super + A to open quick settings.'),
    ('Super + W', 'Toggle tiling', 'Press Super + W to turn tiling on or off for this workspace.'),
    ('Super + V', 'Clipboard history', 'Press Super + V to find something you copied earlier.'),
    ('Super + .', 'Emoji and symbols', 'Press Super and the full stop to pick an emoji or symbol.'),
    if (widget.voice) ('Super + H', 'Voice typing', 'Press Super + H, speak, then press it again: the words are typed for you.'),
    if (widget.striker) ('Super + S', 'Striker', 'Press Super + S and say what to change. Every change has an Undo.'),
  ];

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.current();
    final (key, name, desc) = _lessons[_lesson];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Keyboard Dojo — Lesson ${_lesson + 1} of ${_lessons.length}',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.text),
        ),
        const SizedBox(height: 8),
        Text(
          name,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: p.accent),
        ),
        const SizedBox(height: 8),
        Text(desc, style: TextStyle(fontSize: 14, color: p.text)),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Center(
            child: Text(
              key,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                fontFamily: 'Plus Jakarta Sans',
                color: p.text,
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            PillButton(
              palette: p,
              label: 'Previous',
              filled: false,
              onTap: _lesson > 0 ? () => setState(() => _lesson--) : null,
            ),
            const SizedBox(width: 12),
            PillButton(
              palette: p,
              label: 'Next',
              filled: true,
              onTap: _lesson < _lessons.length - 1 ? () => setState(() => _lesson++) : null,
            ),
          ],
        ),
      ],
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.palette,
    required this.title,
    required this.sub,
    required this.body,
  });

  final ForgePalette palette;
  final String title;
  final String sub;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: palette.text),
        ),
        Text(
          sub,
          style: TextStyle(fontSize: 13, color: palette.dimText),
        ),
        const SizedBox(height: 20),
        body,
      ],
    );
  }
}

class SettingToggle extends StatelessWidget {
  const SettingToggle({
    super.key,
    required this.palette,
    required this.label,
    required this.value,
    this.desc,
    this.status,
    this.failed = false,
    required this.onChanged,
  });

  final ForgePalette palette;
  final String label;
  final bool value;
  final String? desc;
  /// Where this stands, under the description.
  final String? status;
  final bool failed;
  final ValueChanged<bool>? onChanged; // null: not a choice

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: palette.text),
              ),
            ),
            Switch(
              value: value,
              onChanged: onChanged,
              thumbColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.selected) ? palette.onAccent : palette.dimText),
              trackColor: WidgetStateProperty.resolveWith((states) =>
                  states.contains(WidgetState.selected) ? palette.accent : palette.hover),
            ),
          ],
        ),
        if (desc != null && desc!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              desc!,
              style: TextStyle(fontSize: 12, color: palette.dimText),
            ),
          ),
        if (status != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              status!,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: failed ? Theme.of(context).colorScheme.error : palette.text),
            ),
          ),
      ],
    );
  }
}

class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.palette,
    required this.label,
    this.filled = true,
    required this.onTap,
  });

  final ForgePalette palette;
  final String label;
  final bool filled;
  final VoidCallback? onTap; // null disables the button

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: filled ? palette.accent : Colors.transparent,
        foregroundColor: filled ? palette.onAccent : palette.text,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        shape: const StadiumBorder(),
      ),
      onPressed: onTap,
      child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
    );
  }
}
