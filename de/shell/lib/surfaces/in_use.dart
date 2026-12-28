// The list behind the top bar's dot: who is using what, and Stop.

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/access.dart';
import '../services/access_words.dart';
import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import 'ask.dart' show entryFor;

class InUsePopup extends StatelessWidget {
  const InUsePopup({super.key});

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final access = Access.instance;
    final style = StillWater.of(s.palette);
    final dim = weighted(500, size: 13.5, color: style.dim, height: 1.4);
    final uses = access.byApp;
    final said = access.said;
    return GlassPanel(
      id: PaneId.inUse,
      palette: s.palette,
      width: 344,
      radius: 26,
      padding: const EdgeInsets.all(18),
      origin: Alignment.topRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height - 160),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (said != null) ...[
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(said.title, style: weighted(650, size: 16, color: style.ink, height: 1.35)),
                    const SizedBox(height: 2),
                    Text(said.body, style: dim),
                  ]),
                ),
              ),
              if (uses.isNotEmpty) const SizedBox(height: 14),
            ],
            for (final (i, u) in uses.indexed) ...[
              if (i > 0) const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
                decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(18)),
                child: Row(children: [
                  AppTile(path: entryFor(u.app, s.apps)?.iconPath ?? '', name: u.name, size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(u.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 15, color: style.ink, height: 1.35)),
                      if (u.permissions.isNotEmpty)
                        Text(joinWords([for (final p in u.permissions) useWords(p)]), maxLines: 2, overflow: TextOverflow.ellipsis, style: dim),
                      if (u.ending.isNotEmpty)
                        Text('${joinWords([for (final p in u.ending) useWords(p)])}: ends when you close it',
                            maxLines: 3, overflow: TextOverflow.ellipsis, style: dim),
                    ]),
                  ),
                  const SizedBox(width: 6),
                  // Nothing left to take back: only closing the app ends it.
                  if (u.permissions.isNotEmpty)
                  TextButton(
                    onPressed: access.stopping.contains(u.app) ? null : () => access.stop(u),
                    style: TextButton.styleFrom(
                      foregroundColor: style.ink,
                      backgroundColor: style.selected,
                      minimumSize: const Size(62, 44),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                      textStyle: weighted(650, size: 14),
                    ).copyWith(side: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused) ? BorderSide(color: style.accent, width: 2) : null)),
                    child: access.stopping.contains(u.app)
                        ? Text('Stopping…', semanticsLabel: 'Stopping ${u.name}')
                        : Text('Stop', semanticsLabel: 'Stop ${u.name}'),
                  ),
                ]),
              ),
            ],
            if (uses.any((u) => u.permissions.isNotEmpty)) ...[
              const SizedBox(height: 12),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('Stop takes the permission back. The app stays open.', style: dim)),
            ],
          ]),
        ),
      ),
    );
  }
}

/// The dot itself, for the top bar.
class InUseDot extends StatelessWidget {
  const InUseDot({super.key, required this.color, this.label, this.labelStyle});
  final Color color;
  final String? label;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'In use: ${Access.instance.pillText}',
        excludeSemantics: true,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          if (label != null) ...[
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 190),
              child: Text(label!, maxLines: 1, overflow: TextOverflow.ellipsis, style: labelStyle),
            ),
          ],
        ]),
      );
}

/// What a hover over the dot says.
String inUseTip() => [
      for (final u in Access.instance.byApp) '${u.name}: ${joinWords([for (final p in [...u.permissions, ...u.ending]) useWords(p)])}',
    ].join('\n');
