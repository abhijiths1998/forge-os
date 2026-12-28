// A change, or a question about one: the same card in the panel and in the
// assistant.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

/// A change as the core describes it.
class CardData {
  CardData(this.map);
  final Map<String, dynamic> map;

  int get id => map['id'] as int? ?? 0;
  int get group => map['group'] as int? ?? 0;
  String get title => map['title'] as String? ?? '';
  String get from => map['from'] as String? ?? '';
  String get to => map['to'] as String? ?? '';
  String get note => map['note'] as String? ?? '';
  String get state => map['state'] as String? ?? 'failed';
  bool get undoable => map['undoable'] == true && state == 'done';
}

/// A button that can be seen on the glass, dark or light, and shows where the
/// keyboard is.
class Button extends StatelessWidget {
  const Button(this.palette, this.label, this.onTap, {super.key, this.icon, this.filled = false, this.tooltip});

  final ForgePalette palette;
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool filled;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final ink = filled ? textOn(p.accent) : p.text;
    final button = Pressable(
      palette: p,
      enabled: onTap != null,
      child: Material(
        color: filled ? p.accent : p.selected,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          focusColor: p.accent.withValues(alpha: 0.45),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 9 : 14, vertical: 7),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) Icon(icon, size: 15, color: ink),
              if (icon != null && label.isNotEmpty) const SizedBox(width: 5),
              if (label.isNotEmpty) Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 13, color: ink))),
            ]),
          ),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

class ChangeCard extends StatelessWidget {
  const ChangeCard({super.key, required this.palette, required this.card, required this.onUndo, required this.onAnswer});

  final ForgePalette palette;
  final CardData card;
  final VoidCallback onUndo;
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final c = card;
    final pending = c.state == 'pending';
    final faded = c.state == 'undone' || c.state == 'cancelled';
    final (icon, colour) = switch (c.state) {
      'done' => (Icons.check_circle_rounded, p.positive),
      'pending' => (Icons.help_rounded, p.accent),
      'undone' => (Icons.undo_rounded, p.dimText),
      'cancelled' => (Icons.do_not_disturb_on_rounded, p.dimText),
      _ => (Icons.error_rounded, p.negative),
    };
    final value = weighted(650, size: 13, color: faded ? p.dimText : p.text);
    final old = weighted(500, size: 13, color: p.dimText);
    return Semantics(
      container: true,
      child: GlassCard(
        key: ValueKey('card-${c.id}'),
        palette: p,
        selected: !faded,
        radius: 16,
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Icon(icon, size: 17, color: colour),
            const SizedBox(width: 9),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.title, style: weighted(700, size: 13.5, color: p.text)),
                if (c.to.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text.rich(TextSpan(children: [
                      if (c.from.isNotEmpty) TextSpan(text: '${c.from}  →  ', style: old),
                      TextSpan(text: c.to, style: value),
                    ])),
                  ),
              ]),
            ),
            if (c.undoable) ...[const SizedBox(width: 8), Button(p, 'Undo', onUndo, icon: Icons.undo_rounded)],
          ]),
          if (c.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 4),
              child: Text(c.note, style: weighted(500, size: 12, color: p.dimText, height: 1.35)),
            ),
          if (pending)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                Button(p, 'No', () => onAnswer(false)),
                const SizedBox(width: 8),
                Button(p, 'Yes', () => onAnswer(true), filled: true),
              ]),
            ),
        ]),
      ),
    );
  }
}
