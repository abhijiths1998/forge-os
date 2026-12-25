// Small pieces every surface uses: app icons, hover buttons, glass panels.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:forge_ui/forge_ui.dart';

import 'lucide.g.dart';

/// Counts the times forge-daemon has rewritten Forge's icons (they follow the
/// accent): the same path then holds a new picture.
int iconGeneration = 0;

/// Forget every decoded icon.
void iconsChanged() {
  iconGeneration++;
  svg.cache.clear();
  PaintingBinding.instance.imageCache.clear();
  AppTile._full.clear();
}

/// One of the Lucide line icons (lucide.g.dart).
class LineIcon extends StatelessWidget {
  const LineIcon(this.name, {super.key, this.size = 17, required this.color, this.stroke = 1.75});
  final String name;
  final double size, stroke;
  final Color color;

  @override
  Widget build(BuildContext context) => SvgPicture.string(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#000" '
        'stroke-width="$stroke" stroke-linecap="round" stroke-linejoin="round">${lucide[name] ?? ''}</svg>',
        width: size,
        height: size,
        colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
      );
}

/// An app's icon as a squircle tile (dock, minimap): Forge's icons and other
/// full tiles as they are; anything else (a round or free-form logo) set on a
/// quiet squircle, at the same optical size.
class AppTile extends StatefulWidget {
  const AppTile({super.key, required this.path, required this.name, required this.size});
  final String path;
  final String name;
  final double size;

  /// The design's corner radius: 29 % of the size.
  static const radius = 0.29;

  /// Path -> whether the picture fills its square.
  static final _full = <String, bool>{};

  /// Whether this picture (`rgba`, `side` x `side`) is already a tile: it
  /// covers nearly all of its square. A circle covers 79 %, a squircle of the
  /// design's radius 93 %.
  static bool coversItsSquare(Uint8List rgba, int side) {
    var solid = 0;
    for (var i = 3; i < rgba.length; i += 4) {
      if (rgba[i] > 200) solid++;
    }
    return solid > side * side * 0.86;
  }

  static Future<bool> _measure(String path) async {
    const side = 48;
    try {
      final ui.Image image;
      if (path.endsWith('.svg')) {
        final info = await vg.loadPicture(SvgFileLoader(File(path)), null);
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.scale(side / info.size.width, side / info.size.height);
        canvas.drawPicture(info.picture);
        image = await recorder.endRecording().toImage(side, side);
        info.picture.dispose();
      } else {
        final codec = await ui.instantiateImageCodec(await File(path).readAsBytes(), targetWidth: side, targetHeight: side);
        image = (await codec.getNextFrame()).image;
      }
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data != null && coversItsSquare(data.buffer.asUint8List(), side);
    } catch (_) {
      return false;
    }
  }

  @override
  State<AppTile> createState() => _AppTileState();
}

class _AppTileState extends State<AppTile> {
  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void didUpdateWidget(AppTile old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _look();
  }

  void _look() {
    final path = widget.path;
    if (!_drawable || AppTile._full.containsKey(path)) return;
    AppTile._measure(path).then((full) {
      AppTile._full[path] = full;
      if (mounted) setState(() {});
    });
  }

  bool get _drawable => widget.path.endsWith('.svg') || widget.path.endsWith('.png');

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final radius = BorderRadius.circular(size * AppTile.radius);
    if (!_drawable) {
      final p = Theme.of(context).colorScheme;
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: p.primary, borderRadius: radius),
        child: Text(
          widget.name.isEmpty ? '?' : widget.name.characters.first.toUpperCase(),
          // The dock and the player card have no Material above them.
          style: weighted(650, size: size * 0.5, color: textOn(p.primary)).copyWith(decoration: TextDecoration.none),
        ),
      );
    }
    if (AppTile._full[widget.path] ?? true) {
      return ClipRRect(borderRadius: radius, child: AppIcon(path: widget.path, name: widget.name, size: size));
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: dark ? 0.16 : 0.6), borderRadius: radius),
      child: AppIcon(path: widget.path, name: widget.name, size: size * 0.7),
    );
  }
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
      // Decoded at the screen's own pixels: crisp at any scale.
      final px = (size * MediaQuery.devicePixelRatioOf(context)).round();
      return Image.file(File(path), key: ValueKey('$iconGeneration $path'), width: size, height: size, cacheWidth: px, filterQuality: FilterQuality.medium);
    }
    final p = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.primary.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(size / 4)),
      child: Text(
        name.isEmpty ? '?' : name.characters.first.toUpperCase(),
        style: TextStyle(decoration: TextDecoration.none, color: p.onPrimary, fontSize: size * 0.55, fontWeight: FontWeight.w600),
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
