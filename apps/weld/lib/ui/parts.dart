// The small pieces of Weld's pages.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

IconData deviceIcon(String type) => switch (type) {
      'phone' || 'smartphone' => Icons.smartphone_rounded,
      'tablet' => Icons.tablet_rounded,
      'tv' => Icons.tv_rounded,
      'laptop' => Icons.laptop_rounded,
      _ => Icons.desktop_windows_rounded,
    };

/// Text that came from a device: plain, and cut off rather than overflowing.
class Plain extends StatelessWidget {
  const Plain(this.text, {super.key, this.style, this.lines = 1});

  final String text;
  final TextStyle? style;
  final int lines;

  @override
  Widget build(BuildContext context) => Text(text, style: style, maxLines: lines, overflow: TextOverflow.ellipsis);
}

/// A titled card of one page section.
class Section extends StatelessWidget {
  const Section({super.key, required this.palette, required this.title, required this.child, this.trailing});

  final ForgePalette palette;
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(palette);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: GlassCard(
        palette: palette,
        radius: 18,
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            height: 30,
            child: Row(children: [
              Expanded(child: Text(title, style: s.strong)),
              ?trailing,
            ]),
          ),
          const SizedBox(height: 8),
          child,
        ]),
      ),
    );
  }
}

/// A round icon button with its name as tooltip.
class RoundButton extends StatelessWidget {
  const RoundButton({super.key, required this.palette, required this.icon, required this.label, this.onTap});

  final ForgePalette palette;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: label,
        onPressed: onTap,
        icon: Icon(icon, size: 20),
        color: palette.text,
        disabledColor: palette.dimText.withValues(alpha: 0.4),
        style: IconButton.styleFrom(backgroundColor: palette.hover),
      );
}

/// A switch with its title and the sentence saying what it allows.
class SwitchRow extends StatelessWidget {
  const SwitchRow(
      {super.key,
      required this.palette,
      required this.title,
      required this.sentence,
      required this.value,
      required this.onChanged});

  final ForgePalette palette;
  final String title, sentence;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(palette);
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title, style: s.body),
      subtitle: Text(sentence, style: s.small),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// A whole-page state: an icon, what's the matter, and what to do.
class StatePage extends StatelessWidget {
  const StatePage(
      {super.key,
      required this.palette,
      required this.icon,
      required this.title,
      required this.message,
      this.children = const []});

  final ForgePalette palette;
  final IconData icon;
  final String title, message;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(palette);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(color: palette.card, shape: BoxShape.circle),
              child: Icon(icon, size: 34, color: palette.accent),
            ),
            const SizedBox(height: 18),
            Text(title, textAlign: TextAlign.center, style: weighted(700, size: 20, color: palette.text)),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center, style: s.body.copyWith(color: palette.dimText, height: 1.5)),
            if (children.isNotEmpty) const SizedBox(height: 20),
            ...children,
          ]),
        ),
      ),
    );
  }
}

/// A command line to read and copy (Weld never runs it).
class CommandLineBox extends StatelessWidget {
  const CommandLineBox({super.key, required this.palette, required this.command});

  final ForgePalette palette;
  final String command;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(color: palette.card, borderRadius: BorderRadius.circular(12)),
        child: SelectableText(command,
            style: TextStyle(fontFamily: 'monospace', fontSize: 12.5, color: palette.text, height: 1.5)),
      );
}
