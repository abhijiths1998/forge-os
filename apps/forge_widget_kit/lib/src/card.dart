// The glass card a widget sits in, its header, and a widget placed in one.

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'kit.dart';
import 'store.dart';

/// For a bare widget on the wallpaper, with no card behind its text: which
/// ink the picture there wants. Whoever draws the desktop puts it above the
/// widget; without one (a card, a preview) the theme's ink is used.
class WallpaperInk extends InheritedWidget {
  const WallpaperInk({super.key, required this.light, required super.child});

  /// Light ink (the picture there is dark), dark ink, or null: not known.
  final bool? light;

  static bool? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<WallpaperInk>()?.light;

  @override
  bool updateShouldNotify(WallpaperInk old) => old.light != light;
}

/// The card a widget sits in. On the desktop it is hearth-comp's glass, so it
/// paints no fill or rim there; the board and edit mode draw their own.
class WidgetCard extends StatelessWidget {
  const WidgetCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.opaque = false, this.solid = false, this.highlight = false});
  final Widget child;
  final EdgeInsets padding;

  /// No glass behind it (the board, the gallery's previews): a denser fill.
  final bool opaque;

  /// Edit mode: no glass behind any card (its input region covers the
  /// whole layer, so hearth-comp can't tell the cards apart); near opaque.
  final bool solid;

  /// Edit mode's selected card.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = WidgetData.instance.palette;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        // On a pane, a faint fill: the glass and its rim are hearth-comp's.
        color: solid ? p.surface.withValues(alpha: 0.97) : (opaque ? StillWater.of(p).fill : null),
        borderRadius: BorderRadius.circular(widgetRadius),
        // Clear on the glass, not absent: the border also insets the content.
        border: Border.all(color: highlight ? p.accent : (solid ? p.rim : Colors.transparent), width: highlight ? 1.5 : 1),
      ),
      child: DefaultTextStyle.merge(style: TextStyle(color: p.text), child: IconTheme.merge(data: IconThemeData(color: p.text), child: child)),
    );
  }
}

/// A widget's header: icon, title, something on the right.
class WidgetHeader extends StatelessWidget {
  const WidgetHeader({super.key, required this.icon, required this.title, this.trailing});
  final IconData icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = WidgetData.instance.palette;
    return Row(children: [
      Icon(icon, size: 15, color: p.accent),
      const SizedBox(width: 7),
      Expanded(
        child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 12.5, color: p.text)),
      ),
      if (trailing != null) DefaultTextStyle.merge(style: TextStyle(fontSize: 11, color: p.text), child: trailing!),
    ]);
  }
}

/// A widget's content in its card. An unknown kind (a newer widgets.json)
/// shows a placeholder (a widget that throws: see registerWidgets).
class WidgetHost extends StatelessWidget {
  const WidgetHost({super.key, required this.spec, required this.place, this.opaque = false, this.solid = false, this.highlight = false, this.interactive = true});
  final WidgetSpec spec;
  final WidgetPlace place;
  final bool opaque;
  final bool solid;
  final bool highlight;

  /// False in edit mode: the card moves, its buttons don't take clicks.
  final bool interactive;

  @override
  Widget build(BuildContext context) {
    final kind = widgetKinds[spec.kind];
    Widget body;
    if (kind == null) {
      body = Center(child: Text('Unknown widget "${spec.kind}"', style: TextStyle(color: WidgetData.instance.palette.text)));
    } else {
      body = Builder(builder: (context) => kind.build(context, spec, place));
      if (kind.onTap != null && interactive) {
        body = GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => kind.onTap!(spec), child: MouseRegion(cursor: SystemMouseCursors.click, child: body));
      }
    }
    if ((kind?.bare ?? false) && !solid && !opaque) return IgnorePointer(ignoring: !interactive, child: body);
    return WidgetCard(opaque: opaque, solid: solid, highlight: highlight, child: IgnorePointer(ignoring: !interactive, child: body));
  }
}
