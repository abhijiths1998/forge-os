// The questions, and the commit window.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'backend.dart';
import 'model.dart';
import 'ui.dart';
import 'words.dart';

/// The frame every dialog shares.
class DialogFrame extends StatelessWidget {
  const DialogFrame({super.key, required this.title, required this.text, required this.children, required this.actions});

  final String title, text;
  final List<Widget> children, actions;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return Dialog(
      backgroundColor: l.p.surface,
      shape: RoundedRectangleBorder(borderRadius: l.corners),
      insetPadding: const EdgeInsets.all(24),
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: title,
        child: SizedBox(
          width: 600,
          child: Padding(
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: weighted(650, size: 23, color: l.s.ink, height: 1.3)),
                const SizedBox(height: 10),
                Text(text, style: weighted(500, size: 14, color: l.s.dim, height: 1.4)),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(alignment: WrapAlignment.end, spacing: 10, runSpacing: 8, children: actions),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A question from the model, over the window.
class AskDialog extends StatelessWidget {
  const AskDialog({super.key, required this.q, required this.answer});

  final Ask q;
  final void Function(String?) answer;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return DialogFrame(
      title: q.title,
      text: q.text,
      actions: [
        for (final (label, main, value) in q.choices)
          Focus(canRequestFocus: false, child: _Focused(main, Button(label, () => answer(value), main: main))),
      ],
      children: [
        for (final g in q.groups) _Group(g),
        for (final (line, fine) in q.points)
          Padding(
            padding: const EdgeInsets.only(bottom: 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(fine ? Icons.check_rounded : Icons.priority_high_rounded, size: 18, color: l.p.accent),
                const SizedBox(width: 11),
                Expanded(child: Text(line, style: l.s.body)),
              ],
            ),
          ),
      ],
    );
  }
}

/// One project's boxes in a question.
class _Group extends StatefulWidget {
  const _Group(this.group);
  final Group group;

  @override
  State<_Group> createState() => _GroupState();
}

class _GroupState extends State<_Group> {
  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    final g = widget.group;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(g.title, style: l.s.strong),
          if (g.note.isNotEmpty) Text(g.note, style: l.s.body),
          if (g.note.isEmpty && g.items.isEmpty) Text('Nothing new to send.', style: l.s.small),
          for (final i in g.items)
            Row(
              children: [
                Tick(i.on, () => setState(() => i.on = !i.on), label: i.label),
                const SizedBox(width: 6),
                Expanded(child: Text(i.label, style: l.s.body)),
              ],
            ),
        ],
      ),
    );
  }
}

/// Gives the suggested button the keyboard when its dialog opens.
class _Focused extends StatefulWidget {
  const _Focused(this.take, this.child);
  final bool take;
  final Widget child;

  @override
  State<_Focused> createState() => _FocusedState();
}

class _FocusedState extends State<_Focused> {
  final _scope = FocusScopeNode();

  @override
  void initState() {
    super.initState();
    if (widget.take) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scope.nextFocus();
      });
    }
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FocusScope(node: _scope, child: widget.child);
}

/// Shows the changes of one repository, lets files and message be chosen, and
/// commits (and pushes).
Future<void> commitDialog(BuildContext context, Model m, Json repo) async {
  final path = repo['path'] as String;
  final preview = await m.preview(path);
  if (preview == null || !context.mounted) return;
  final look = Style.of(context);
  await showDialog<void>(
    context: context,
    builder: (_) => Style(
      look: look,
      child: CommitDialog(m: m, repo: repo, preview: preview),
    ),
  );
}

class CommitDialog extends StatefulWidget {
  const CommitDialog({super.key, required this.m, required this.repo, required this.preview});

  final Model m;
  final Json repo, preview;

  @override
  State<CommitDialog> createState() => _CommitDialogState();
}

class _CommitDialogState extends State<CommitDialog> {
  late final List<Json> _files = (widget.preview['files'] as List).cast<Json>();
  // Anything with a warning starts unticked.
  late final Set<String> _on = {
    for (final f in _files)
      if (f['warning'] == null) f['path'] as String,
  };
  late final _message = TextEditingController(text: widget.preview['message'] as String? ?? '');
  bool _trusted = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _go(bool push) async {
    final m = widget.m, path = widget.repo['path'] as String;
    final files = [
      for (final f in _files)
        if (_on.contains(f['path'])) f['path'] as String,
    ];
    Navigator.pop(context);
    if (await m.commit(path, files, _message.text, _trusted) && push) await m.push([path]);
  }

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    final name = widget.repo['name'] as String;
    final needs = widget.preview['needs_trust'] as String?;
    final hooks = widget.preview['hooks'] == true;
    final ready = _on.isNotEmpty && _message.text.trim().isNotEmpty && (needs == null || _trusted);
    return DialogFrame(
      title: 'Commit $name',
      text: 'Choose the files to save in git.',
      actions: [
        Button('Cancel', () => Navigator.pop(context)),
        Button('Commit', ready ? () => _go(false) : null),
        if (widget.repo['remote'] != null) Button('Commit and push', ready ? () => _go(true) : null, main: true),
      ],
      children: [
        for (final f in _files)
          Row(
            children: [
              Tick(_on.contains(f['path']), () {
                setState(() => _on.contains(f['path']) ? _on.remove(f['path']) : _on.add(f['path'] as String));
              }, label: f['path'] as String),
              const SizedBox(width: 6),
              Expanded(child: Text(_shown(f['path'] as String), style: l.s.strong)),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  f['warning'] as String? ?? _state(f['state'] as String),
                  textAlign: TextAlign.right,
                  style: l.s.small,
                ),
              ),
            ],
          ),
        const SizedBox(height: 14),
        Text('Message', style: l.s.small),
        const SizedBox(height: 6),
        TextField(controller: _message, style: l.s.body, minLines: 1, maxLines: 5, onChanged: (_) => setState(() {})),
        if (needs != null || hooks) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Tick(_trusted, () => setState(() => _trusted = !_trusted), label: 'Let this repository run its own programs'),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  needs ?? 'Run this repository\'s own hooks. They are its own programs: only if you trust it.',
                  style: l.s.small,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        Text('${many(_on.length, 'file')} of ${_files.length} chosen', style: l.s.small),
      ],
    );
  }

  static String _shown(String key) => key.startsWith('\u0000') ? '(a name that is not text)' : key;

  static String _state(String s) => s.isEmpty ? '' : s[0].toUpperCase() + s.substring(1);
}
