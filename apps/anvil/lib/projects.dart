// New project from a template, and what an existing one needs.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core.dart';
import 'toolchains.dart';
import 'widgets.dart';

/// "~/x" as the folder it means.
String expand(String path, String home) => path == '~' || path.startsWith('~/') ? '$home${path.substring(1)}' : path;

class Field extends StatelessWidget {
  const Field({super.key, required this.palette, required this.label, required this.controller, this.onSubmit, this.hint});
  final ForgePalette palette;
  final String label;
  final String? hint;
  final TextEditingController controller;
  final VoidCallback? onSubmit;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        onSubmitted: (_) => onSubmit?.call(),
        style: TextStyle(fontSize: 13.5, color: palette.text),
        decoration: InputDecoration(labelText: label, hintText: hint, isDense: true, border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
      );
}

class NewProject extends StatefulWidget {
  const NewProject({super.key, required this.core, required this.palette, required this.home});
  final Core core;
  final ForgePalette palette;
  final String home;

  @override
  State<NewProject> createState() => _NewProjectState();
}

class _NewProjectState extends State<NewProject> {
  List<Json> _templates = [];
  String? _picked, _made, _next, _error;
  final _name = TextEditingController();
  late final _folder = TextEditingController(text: '~/Projects');

  @override
  void initState() {
    super.initState();
    widget.core.run(['templates']).then((l) {
      if (mounted) setState(() => _templates = (l as List).cast<Json>());
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _folder.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_picked == null) return setState(() => _error = 'Pick a kind of project first.');
    setState(() { _error = null; _made = null; });
    try {
      final folder = expand(_folder.text.trim(), widget.home);
      await Directory(folder).create(recursive: true);
      final r = await widget.core.run(['new', _picked!, _name.text.trim(), folder]) as Json;
      if (mounted) setState(() { _made = r['path'] as String; _next = r['next'] as String; });
    } on AnvilError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on FileSystemException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
      PageTitle('New project', 'With git, a formatter, a test and a debug target, ready for Smithy.', palette: p),
      LayoutBuilder(builder: (context, box) {
        final columns = (box.maxWidth / 225).floor().clamp(1, 4);
        final width = (box.maxWidth - (columns - 1) * 10) / columns;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final t in _templates)
            SizedBox(
              width: width,
              child: Semantics(
                selected: _picked == t['id'],
                child: GlassCard(
                  key: ValueKey('template-${t['id']}'),
                  palette: p,
                  selected: _picked == t['id'],
                  onTap: () => setState(() => _picked = t['id'] as String),
                  child: SizedBox(
                    height: 54,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text(t['name'] as String, style: strong(p, 13.5))),
                        if (_picked == t['id']) Icon(Icons.check_circle, size: 16, color: p.accent),
                      ]),
                      const SizedBox(height: 3),
                      Text(t['summary'] as String, style: dim(p, 11.5), maxLines: 2, overflow: TextOverflow.ellipsis),
                    ]),
                  ),
                ),
              ),
            ),
        ]);
      }),
      const SizedBox(height: 18),
      Row(children: [
        Expanded(child: Field(palette: p, label: 'Name', hint: 'my-project', controller: _name, onSubmit: _create)),
        const SizedBox(width: 10),
        Expanded(flex: 2, child: Field(palette: p, label: 'In the folder', controller: _folder, onSubmit: _create)),
        const SizedBox(width: 10),
        PillButton(palette: p, label: 'Create', filled: true, onTap: _create),
      ]),
      const SizedBox(height: 14),
      if (_error != null) Notice(_error!, palette: p, colour: bad(p), icon: Icons.error_outline),
      if (_made != null) ...[
        Notice('Made $_made\nNext, in that folder: $_next', palette: p, colour: good(p), icon: Icons.check_circle_outline),
        Align(
          alignment: Alignment.centerLeft,
          child: PillButton(
            palette: p,
            label: 'Open in Smithy',
            icon: Icons.edit_outlined,
            onTap: () => Process.start('meniscus', ['-e', 'smithy', '.'], workingDirectory: _made, mode: ProcessStartMode.detached)
                .then((_) {}, onError: (Object _) => setState(() => _error = 'Smithy could not be opened from here.')),
          ),
        ),
      ],
    ]);
  }
}

class OpenProject extends StatefulWidget {
  const OpenProject({super.key, required this.core, required this.palette, this.folder});
  final Core core;
  final ForgePalette palette;

  /// Checked right away.
  final String? folder;

  @override
  State<OpenProject> createState() => _OpenProjectState();
}

class _OpenProjectState extends State<OpenProject> {
  late final _path = TextEditingController(text: widget.folder ?? '');
  Json? _result;
  String? _error, _message;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.folder != null) _check();
  }

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final path = expand(_path.text.trim(), Platform.environment['HOME'] ?? '');
    if (path.isEmpty) return;
    setState(() { _error = null; _result = null; });
    try {
      final r = await widget.core.run(['open', path]) as Json;
      if (mounted) setState(() => _result = r);
    } on AnvilError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _install(List<String> packages) async {
    setState(() { _busy = true; _error = null; _message = null; });
    try {
      final args = ['add', '--packages', packages.join(',')];
      final plan = await widget.core.run([...args, '--dry-run']) as Json;
      final list = plan['install'] as List;
      if (!mounted) return;
      if (list.isEmpty) {
        _message = 'Nothing here can be installed from the repositories.';
      } else if (await ask(context, widget.palette,
          title: 'Install ${list.length} packages?', yes: 'Install', body: PlanList(palette: widget.palette, plan: plan))) {
        await widget.core.run([...args, '--yes']);
        _message = 'Installed.';
        await _check();
      }
    } on AnvilError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final needs = (_result?['needs'] as List?)?.cast<Json>() ?? [];
    final missing = {for (final n in needs) if (n['status'] != 'ok') n['package'] as String}.toList();
    return ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
      PageTitle('Open a project', 'Reads its files and says what is missing. Nothing in the folder is run.', palette: p),
      Row(children: [
        Expanded(child: Field(palette: p, label: 'Project folder', hint: '~/Projects/thing', controller: _path, onSubmit: _check)),
        const SizedBox(width: 10),
        PillButton(palette: p, label: 'Check', filled: true, onTap: _check),
      ]),
      const SizedBox(height: 14),
      if (_error != null) Notice(_error!, palette: p, colour: bad(p), icon: Icons.error_outline),
      if (_message != null) Notice(_message!, palette: p, colour: good(p), icon: Icons.check_circle_outline),
      if (_result == null && _error == null)
        GlassCard(
          palette: p,
          child: Text(
              'Give the folder of a project. Anvil reads package.json, Cargo.toml, pyproject.toml, go.mod, CMakeLists.txt, pom.xml, build.gradle, pubspec.yaml, platformio.ini, Dockerfile and the like, then lists each tool they ask for: here, too old or missing.',
              style: dim(p, 12.5)),
        ),
      if (_result != null) ...[
        Text((_result!['files'] as List).isEmpty ? 'No project files Anvil knows here.' : 'Read: ${(_result!['files'] as List).join(', ')}', style: dim(p)),
        const SizedBox(height: 10),
        for (final n in needs)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GlassCard(
              palette: p,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(n['name'] as String, style: strong(p, 13.5)),
                    Text(
                        [
                          'asked for by ${n['because']}',
                          if (n['wanted'] != null) 'wants ${n['wanted']} or newer',
                          if (n['found'] != null) 'here: ${n['found']}',
                          if (n['status'] != 'ok') 'package ${n['package']}',
                        ].join(' · '),
                        style: dim(p, 11.5)),
                  ]),
                ),
                switch (n['status']) {
                  'ok' => Tag('Here', good(p), palette: p),
                  'old' => Tag('Too old', warn(p), palette: p),
                  _ => Tag('Missing', bad(p), palette: p),
                },
              ]),
            ),
          ),
        for (final note in (_result!['notes'] as List)) Notice('$note', palette: p),
        if (missing.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: PillButton(palette: p, filled: true, label: _busy ? 'Working…' : 'Install what is missing', onTap: _busy ? null : () => _install(missing)),
          ),
      ],
    ]);
  }
}
