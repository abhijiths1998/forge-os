// Small pieces every surface uses: app icons, hover buttons, glass panels.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:forge_ui/forge_ui.dart';

/// Counts the times forge-daemon has rewritten Forge's icons (they follow the
/// accent): the same path then holds a new picture.
int iconGeneration = 0;

/// Forget every decoded icon.
void iconsChanged() {
  iconGeneration++;
  svg.cache.clear();
  PaintingBinding.instance.imageCache.clear();
}

/// An app icon from a file path (svg or png), or a letter tile.
class AppIcon extends StatelessWidget {
  const AppIcon({super.key, required this.path, required this.name, this.size = 24});
  final String path;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (path.endsWith('.svg')) {
      return SvgPicture.file(File(path), key: ValueKey('$iconGeneration $path'), width: size, height: size);
    }
    if (path.endsWith('.png')) {
      return Image.file(File(path), key: ValueKey('$iconGeneration $path'), width: size, height: size, cacheWidth: (size * 2).round(), filterQuality: FilterQuality.medium);
    }
    final p = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.primary.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(size / 4)),
      child: Text(
        name.isEmpty ? '?' : name.characters.first.toUpperCase(),
        style: TextStyle(color: p.onPrimary, fontSize: size * 0.55, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// A rounded, hover-highlighted tap target.
class HoverButton extends StatefulWidget {
  const HoverButton({
    super.key,
    required this.child,
    this.onTap,
    this.onSecondaryTap,
    this.tooltip,
    this.selected = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    this.radius = 10,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onSecondaryTap;
  final String? tooltip;
  final bool selected;
  final EdgeInsets padding;
  final double radius;

  @override
  State<HoverButton> createState() => _HoverButtonState();
}

class _HoverButtonState extends State<HoverButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    Widget w = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTap: widget.onSecondaryTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: widget.selected
                ? accent.withValues(alpha: 0.28)
                : _hover
                    ? onSurface.withValues(alpha: 0.10)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: widget.child,
        ),
      ),
    );
    if (widget.tooltip != null) {
      w = Tooltip(message: widget.tooltip!, waitDuration: const Duration(milliseconds: 500), child: w);
    }
    return w;
  }
}

/// A floating glass panel (the compositor's blur shows through when on).
class GlassPanel extends StatelessWidget {
  const GlassPanel({super.key, required this.palette, required this.child, this.width, this.padding = const EdgeInsets.all(16)});
  final ForgePalette palette;
  final Widget child;
  final double? width;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      padding: padding,
      decoration: BoxDecoration(
        color: palette.window.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.rim),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 10))],
      ),
      child: child,
    );
  }
}
