// Small pieces the window shares.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

// The theme's own colours for well, careful and wrong.
Color good(ForgePalette p) => p.positive;
Color warn(ForgePalette p) => p.colours.base.neutral;
Color bad(ForgePalette p) => p.negative;

TextStyle dim(ForgePalette p, [double size = 12.5]) => TextStyle(fontSize: size, color: p.dimText);
TextStyle strong(ForgePalette p, [double size = 14]) => TextStyle(fontSize: size, fontWeight: FontWeight.w600, color: p.text);

class PageTitle extends StatelessWidget {
  const PageTitle(this.title, this.hint, {super.key, required this.palette});
  final String title, hint;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(header: true, child: Text(title, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: palette.text))),
          const SizedBox(height: 4),
          Text(hint, style: dim(palette, 13)),
        ]),
      );
}

/// A short word in a tinted pill: state, not a button.
class Tag extends StatelessWidget {
  const Tag(this.text, this.colour, {super.key, required this.palette});
  final String text;
  final Color colour;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: colour.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(10)),
        child: Text(text,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                // Readable on light glass too.
                color: Color.lerp(colour, palette.text, 0.35))),
      );
}

class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, required this.palette, this.colour, this.icon = Icons.info_outline});
  final String text;
  final ForgePalette palette;
  final Color? colour;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: GlassCard(
          palette: palette,
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 17, color: colour ?? warn(palette)),
            const SizedBox(width: 10),
            Expanded(child: SelectableText(text, style: TextStyle(fontSize: 12.5, color: palette.text))),
          ]),
        ),
      );
}

/// A yes-or-no sheet with whatever has to be read first.
Future<bool> ask(BuildContext context, ForgePalette p, {required String title, required Widget body, required String yes}) async {
  final answer = await showDialog<bool>(
    context: context,
    builder: (context) => Dialog(
      // A step up from the window, not a hole in it.
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: strong(p, 18)),
            const SizedBox(height: 12),
            Flexible(child: SingleChildScrollView(child: body)),
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(context, false)),
              const SizedBox(width: 8),
              PillButton(palette: p, label: yes, filled: true, onTap: () => Navigator.pop(context, true)),
            ]),
          ]),
        ),
      ),
    ),
  );
  return answer ?? false;
}

class Field extends StatelessWidget {
  const Field({super.key, required this.palette, required this.label, required this.controller, this.onSubmit, this.hint, this.onChanged});
  final ForgePalette palette;
  final String label;
  final String? hint;
  final TextEditingController controller;
  final VoidCallback? onSubmit;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        onSubmitted: (_) => onSubmit?.call(),
        onChanged: onChanged,
        style: TextStyle(fontSize: 13.5, color: palette.text),
        decoration: InputDecoration(labelText: label, hintText: hint, isDense: true, border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
      );
}

const mouldIcons = {
  'code': Icons.code,
  'book': Icons.menu_book_outlined,
  'game': Icons.sports_esports_outlined,
  'brush': Icons.brush_outlined,
  'leaf': Icons.eco_outlined,
  'briefcase': Icons.work_outline,
  'music': Icons.music_note_outlined,
  'moon': Icons.dark_mode_outlined,
  'star': Icons.star_outline,
};

/// A chip that is on or off.
class Toggle extends StatelessWidget {
  const Toggle(this.label, this.on, this.changed, {super.key, required this.palette, this.tooltip});
  final String label;
  final String? tooltip;
  final bool on;
  final ValueChanged<bool> changed;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => FilterChip(
        label: Text(label),
        tooltip: tooltip,
        selected: on,
        onSelected: changed,
        backgroundColor: palette.card,
        selectedColor: palette.selected,
        checkmarkColor: palette.accent,
        side: BorderSide.none,
        labelStyle: TextStyle(fontSize: 12.5, color: palette.text),
      );
}
