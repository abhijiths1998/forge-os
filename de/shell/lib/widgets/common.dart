// Small pieces every surface uses: app icons, hover buttons, glass panels.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/dock_model.dart' show unknownIcon;
import '../services/panes.dart';
import '../services/pictures.dart';
import 'lucide.g.dart';

/// Counts the times hearth-daemon has rewritten Forge's icons (they follow the
/// accent): the same path then holds a new picture.
int iconGeneration = 0;

/// Forget every decoded icon.
void iconsChanged() {
  iconGeneration++;
  svg.cache.clear();
  PaintingBinding.instance.imageCache.clear();
  AppTile._full.clear();
  forgetSvgs();
}

/// One of the Lucide line icons (lucide.g.dart).
class LineIcon extends StatelessWidget {
  const LineIcon(this.name, {super.key, this.size = 17, this.color, this.stroke = 1.75});
  final String name;
  final double size, stroke;

  /// The icon theme's unless given.
  final Color? color;

  @override
  Widget build(BuildContext context) => SvgPicture.string(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#000" '
        'stroke-width="$stroke" stroke-linecap="round" stroke-linejoin="round">${lucide[name] ?? ''}</svg>',
        width: size,
        height: size,
        colorFilter: ColorFilter.mode(color ?? IconTheme.of(context).color ?? const Color(0xFFF3F1F6), BlendMode.srcIn),
      );
}

/// A box whose app isn't known: a grey tile with a question mark, nobody's
/// colour and nobody's letter.
class _UnknownTile extends StatelessWidget {
  const _UnknownTile({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: const Color(0xFF6E6C76), borderRadius: BorderRadius.circular(size * AppTile.radius)),
        child: LineIcon('circle-help', size: size * 0.6, color: Colors.white),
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
        final text = await svgText(path);
        if (text == null) return false;
        final info = await vg.loadPicture(SvgStringLoader(text), null);
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.scale(side / info.size.width, side / info.size.height);
        canvas.drawPicture(info.picture);
        image = await recorder.endRecording().toImage(side, side);
        info.picture.dispose();
      } else {
        final decoded = await decodePicture(path, side: side, square: true);
        if (decoded == null) return false;
        image = decoded;
      }
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data != null && coversItsSquare(data.buffer.asUint8List(), side);
    } catch (_) {
      return false;
    }
  }

  /// Measures the picture once; true if it is a tile of its own.
  static Future<bool> look(String path) async => _full[path] ??= await _measure(path);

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
    AppTile.look(path).then((_) {
      if (mounted) setState(() {});
    });
  }

  bool get _drawable => widget.path.endsWith('.svg') || widget.path.endsWith('.png');

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final radius = BorderRadius.circular(size * AppTile.radius);
    if (widget.path == unknownIcon) return _UnknownTile(size: size);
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
    if (path == unknownIcon) return _UnknownTile(size: size);
    final p = Theme.of(context).colorScheme;
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.primary.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(size / 4)),
      child: Text(
        name.isEmpty ? '?' : name.characters.first.toUpperCase(),
        style: TextStyle(decoration: TextDecoration.none, color: p.onPrimary, fontSize: size * 0.55, fontWeight: FontWeight.w600),
      ),
    );
    if (path.endsWith('.svg')) {
      return FutureBuilder<String?>(
        key: ValueKey('$iconGeneration $path'),
        future: svgText(path),
        initialData: svgLoaded[path],
        builder: (_, text) {
          if (text.data != null) return SvgPicture.string(text.data!, width: size, height: size);
          return text.connectionState == ConnectionState.done ? letter : SizedBox.square(dimension: size);
        },
      );
    }
    if (path.endsWith('.png')) return Picture(path, size: size, generation: iconGeneration, fallback: letter);
    return letter;
  }
}

/// An app with a window that wants to be looked at (it opened or was raised
/// while the person was busy elsewhere): a dot on its icon, and words for a
/// screen reader. The dot swells once as it appears and is then still, so an
/// idle desktop draws nothing.
class Waiting extends StatelessWidget {
  const Waiting({super.key, required this.waiting, required this.name, required this.child, this.dot = 10});
  final bool waiting;
  final String name;
  final Widget child;
  final double dot;

  static const pulse = Duration(milliseconds: 600);

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Semantics(
      container: waiting,
      liveRegion: waiting,
      label: waiting ? '$name is waiting' : null,
      child: Stack(clipBehavior: Clip.none, children: [
        child,
        if (waiting)
          Positioned(
            key: const ValueKey('waiting'),
            right: -dot / 4,
            top: -dot / 4,
            width: dot,
            height: dot,
            child: IgnorePointer(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : pulse,
                builder: (context, t, child) => Transform.scale(scale: 1 + 0.7 * math.sin(math.pi * t), child: child),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: dot / 6),
                    boxShadow: const [BoxShadow(color: Color(0x660B1024), blurRadius: 3)],
                  ),
                ),
              ),
            ),
          ),
      ]),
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

/// A panel on hearth-comp's glass: only its content is painted here (the
/// pane, its rim, tint and shadow are the compositor's).
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.id,
    required this.palette,
    required this.child,
    this.width,
    this.padding = const EdgeInsets.all(16),
    this.radius = 26,
    this.origin = Alignment.center,
    this.onTap,
  });

  /// A click on the panel itself.
  final VoidCallback? onTap;

  /// Its [PaneId].
  final int id;
  final ForgePalette palette;
  final Widget child;
  final double? width;
  final EdgeInsets padding;
  final double radius;

  /// What it grows from.
  final Alignment origin;

  @override
  Widget build(BuildContext context) {
    final style = StillWater.of(palette);
    return GlassSurface(
      id: id,
      radius: radius,
      origin: origin,
      // A click on the panel's own empty space is not a click outside it.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap ?? () {},
        child: Material(
          type: MaterialType.transparency,
          textStyle: style.body,
          child: SizedBox(
            width: width,
            child: Padding(padding: padding, child: IconTheme.merge(data: IconThemeData(color: style.ink), child: child)),
          ),
        ),
      ),
    );
  }
}

/// Something on the glass that can be pressed: fills on hover (120 ms) and
/// shrinks to 0.97 while held.
class Press extends StatefulWidget {
  const Press({
    super.key,
    required this.child,
    this.onTap,
    this.onSecondaryTap,
    this.fill = Colors.transparent,
    this.hover,
    this.radius = 14,
    this.padding = EdgeInsets.zero,
    this.width,
    this.height,
  });
  final Widget child;
  final VoidCallback? onTap, onSecondaryTap;
  final Color fill;

  /// The fill under the pointer; a shade more white unless given.
  final Color? hover;
  final double radius;
  final EdgeInsets padding;
  final double? width, height;

  @override
  State<Press> createState() => _PressState();
}

class _PressState extends State<Press> {
  bool _hover = false, _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final hover = widget.hover ?? Color.alphaBlend(Colors.white.withValues(alpha: 0.07), widget.fill);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = _down = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        onTap: widget.onTap,
        onSecondaryTap: widget.onSecondaryTap,
        child: AnimatedScale(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          scale: _down ? 0.97 : 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: widget.width,
            height: widget.height,
            padding: widget.padding,
            decoration: BoxDecoration(color: _hover && enabled ? hover : widget.fill, borderRadius: BorderRadius.circular(widget.radius)),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
