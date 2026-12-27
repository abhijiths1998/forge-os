// Small pieces of the window.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core/store.dart';

/// An installed app's icon, read afresh (an edit keeps the file's name).
class AppIcon extends StatelessWidget {
  const AppIcon({super.key, required this.store, required this.id, required this.size});

  final Store store;
  final String id;
  final double size;

  @override
  Widget build(BuildContext context) {
    final file = File(store.iconFile(id, size > 64 ? 256 : 64));
    if (!file.existsSync()) return Icon(Icons.public_rounded, size: size);
    return Image.memory(file.readAsBytesSync(),
        width: size, height: size, filterQuality: FilterQuality.medium, gaplessPlayback: true);
  }
}

class Banner2 extends StatelessWidget {
  const Banner2({super.key, required this.palette, required this.text, this.error = false});

  final ForgePalette palette;
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Container(
          margin: const EdgeInsets.fromLTRB(32, 0, 32, 10),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(color: palette.card, borderRadius: BorderRadius.circular(12)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(error ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
                size: 18, color: error ? palette.negative : palette.text),
            const SizedBox(width: 10),
            Flexible(child: Text(text, style: StillWater.of(palette).small.copyWith(color: palette.text))),
          ]),
        ),
      );
}

/// Shows exactly what goes. Answers whether to keep the sign-in data, or
/// null for "don't remove".
class RemoveDialog extends StatefulWidget {
  const RemoveDialog({super.key, required this.palette, required this.plan, required this.base, required this.home});

  final ForgePalette palette;
  final Removal plan;
  final String home;

  /// The data folder everything listed is in.
  final String base;

  @override
  State<RemoveDialog> createState() => _RemoveDialogState();
}

class _RemoveDialogState extends State<RemoveDialog> {
  bool _keep = false;

  String get _base => widget.home.isNotEmpty && widget.base.startsWith('${widget.home}/')
      ? '~${widget.base.substring(widget.home.length)}'
      : widget.base;

  String _inBase(String path) => path.substring(widget.base.length + 1);

  @override
  Widget build(BuildContext context) {
    final p = widget.palette, s = StillWater.of(p), plan = widget.plan;
    final paths = [
      for (final f in plan.files) _inBase(f),
      if (plan.data != null && !_keep) '${_inBase(plan.data!)}/   (sign-in data)',
    ];
    return Dialog(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Remove ${plan.app.name}?', style: weighted(700, size: 17, color: s.ink)),
            const SizedBox(height: 10),
            Text('This deletes, in $_base:', style: s.small),
            const SizedBox(height: 6),
            Flexible(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(12)),
                child: SingleChildScrollView(
                  child: SelectableText(paths.join('\n'),
                      style: TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.6, color: s.ink)),
                ),
              ),
            ),
            const SizedBox(height: 10),
            if (plan.data != null)
              CheckboxListTile(
                key: const ValueKey('keep'),
                value: !_keep,
                onChanged: (v) => setState(() => _keep = !(v ?? true)),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Delete its sign-in data too'),
                subtitle: const Text('Cookies and everything else the site stored. This cannot be undone.'),
              )
            else
              Text(
                  plan.app.shared
                      ? 'Your browser\'s own profile and sign-ins are not touched.'
                      : 'It has no sign-in data yet.',
                  style: s.small),
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(autofocus: true, onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton(
                  key: const ValueKey('confirm-remove'),
                  onPressed: () => Navigator.pop(context, _keep),
                  child: const Text('Remove')),
            ]),
          ]),
        ),
      ),
    );
  }
}
