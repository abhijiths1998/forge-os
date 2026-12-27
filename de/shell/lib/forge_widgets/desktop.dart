// The desktop widgets: the "widgets" view, a bottom-layer surface over the
// wallpaper and under the windows. Only the cards take clicks (the runner
// gets their rects; hearth-comp draws glass behind each).
//
// Edit mode (from the board, a right-click on a widget, or Temper)
// lifts the layer over the windows and dims them: drag a card to move it,
// its corner to resize, ⋯ for options, × to remove, "Add widget" for the
// gallery. Esc or Done ends it.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import '../services/shell_state.dart';
import 'editor.dart';
import 'ink.dart';

/// Positions snap to this grid.
const _grid = 8.0;

class DesktopWidgets extends StatefulWidget {
  const DesktopWidgets({super.key});

  @override
  State<DesktopWidgets> createState() => _DesktopWidgetsState();
}

class _DesktopWidgetsState extends State<DesktopWidgets> {
  final _store = WidgetsStore.instance;
  String? _selected;
  bool _gallery = false;
  WidgetSpec? _options;
  Size _size = Size.zero;

  @override
  void initState() {
    super.initState();
    _store.optionsRequest.addListener(_asked);
  }

  @override
  void dispose() {
    _store.optionsRequest.removeListener(_asked);
    super.dispose();
  }

  /// A widget's own "choose…" button: its options, in edit mode.
  void _asked() {
    final w = _store.optionsRequest.value;
    if (w == null || !_store.desktop.contains(w)) return;
    _store.optionsRequest.value = null;
    setState(() {
      _selected = w.id;
      _options = w;
    });
    _store.setEditing(true);
  }

  void _report() {
    if (!mounted) return;
    final editing = _store.editing;
    // A bare widget (the big clock) gets no glass and lets clicks through.
    final rects = [
      for (final w in _store.desktop)
        if (editing || !(widgetKinds[w.kind]?.bare ?? false)) _place(w),
    ];
    ShellState.instance.setWidgetsSurface(
      // Shown for a first run too: the starter set needs the free size.
      visible: editing || _store.desktop.isNotEmpty || _store.needsSeed,
      front: editing,
      rects: [...rects, if (editing) Offset.zero & _size],
    );
  }

  /// A card's rect, kept inside the free area (the screen may have shrunk).
  Rect _place(WidgetSpec w) {
    final kind = widgetKinds[w.kind];
    final min = kind?.min ?? const Size(120, 80);
    final width = w.w.clamp(min.width, _size.width.clamp(min.width, double.infinity));
    final height = w.h.clamp(min.height, _size.height.clamp(min.height, double.infinity));
    final centred = (kind?.bare ?? false) && w.opt('center', true);
    final x = (centred ? (_size.width - width) / 2 : w.x).clamp(0.0, (_size.width - width).clamp(0.0, double.infinity));
    final y = w.y.clamp(0.0, (_size.height - height).clamp(0.0, double.infinity));
    return Rect.fromLTWH(x, y, width, height);
  }

  void _done() {
    setState(() {
      _selected = null;
      _gallery = false;
      _options = null;
    });
    _store.setEditing(false);
  }

  void _add(WidgetKind k) {
    // In the middle, nudged down-right past cards already there.
    var r = Rect.fromCenter(center: _size.center(Offset.zero), width: k.size.width, height: k.size.height);
    while (_store.desktop.any((w) => (w.rect.topLeft - r.topLeft).distance < 12) && r.bottom < _size.height - 24) {
      r = r.shift(const Offset(24, 24));
    }
    final spec = WidgetSpec(id: WidgetsStore.newId(), kind: k.id, x: _snap(r.left), y: _snap(r.top), w: k.size.width, h: k.size.height);
    _store.desktop.add(spec);
    _store.changed();
    setState(() {
      _gallery = false;
      _selected = spec.id;
    });
  }

  static double _snap(double v) => (v / _grid).round() * _grid;

  @override
  Widget build(BuildContext context) {
    // Rebuilt by the surface (main.dart), which holds changes back while the
    // desktop is covered (gate.dart).
    return LayoutBuilder(builder: (context, c) {
        _size = c.biggest;
        if (_store.needsSeed && !_size.isEmpty && _size.width > 400) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _store.seed(_size));
        }
        WidgetsBinding.instance.addPostFrameCallback((_) => _report());
        final editing = _store.editing;
        final cards = [for (final w in _store.desktop) (w, _place(w))];
        return Material(
          color: Colors.transparent,
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): editing ? _done : () {}},
            child: Focus(
              autofocus: true,
              child: Stack(children: [
                if (editing)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() {
                        _selected = null;
                        _gallery = false;
                        _options = null;
                      }),
                      child: CustomPaint(painter: _Backdrop([for (final (_, r) in cards) r], ShellState.instance.palette.accent)),
                    ),
                  ),
                for (final (w, r) in cards)
                  Positioned.fromRect(
                    key: ValueKey(w.id),
                    rect: r,
                    child: editing ? _EditableCard(spec: w, rect: r, selected: _selected == w.id, area: _size, onSelect: () => setState(() => _selected = w.id), onOptions: () => setState(() => _options = w)) : _LiveCard(spec: w, onEdit: () {
                      setState(() => _selected = w.id);
                      _store.setEditing(true);
                    }, light: (widgetKinds[w.kind]?.bare ?? false) ? lightInkFor(ShellState.instance.backdrop, _size, inkRect(r)) : null),
                  ),
                if (editing && !_gallery && _options == null)
                  Positioned(top: 16, left: 0, right: 0, child: Center(child: _Toolbar(onAdd: () => setState(() => _gallery = true), onDone: _done))),
                if (editing && _gallery) Center(child: Gallery(onPick: _add, onClose: () => setState(() => _gallery = false))),
                if (editing && _options != null) Center(child: OptionsSheet(spec: _options!, onClose: () => setState(() => _options = null))),
              ]),
            ),
          ),
        );
    });
  }
}

/// A widget at rest: live, a right-click starts edit mode.
class _LiveCard extends StatelessWidget {
  const _LiveCard({required this.spec, required this.onEdit, this.light});
  final WidgetSpec spec;
  final VoidCallback onEdit;

  /// The ink the wallpaper behind a bare widget wants.
  final bool? light;

  @override
  Widget build(BuildContext context) => GestureDetector(onSecondaryTap: onEdit, child: WallpaperInk(light: light, child: WidgetHost(spec: spec, place: WidgetPlace.desktop)));
}

class _EditableCard extends StatelessWidget {
  const _EditableCard({required this.spec, required this.rect, required this.selected, required this.area, required this.onSelect, required this.onOptions});
  final WidgetSpec spec;
  final Rect rect;
  final bool selected;
  final Size area;
  final VoidCallback onSelect, onOptions;

  @override
  Widget build(BuildContext context) {
    final store = WidgetsStore.instance;
    final p = ShellState.instance.palette;
    final kind = widgetKinds[spec.kind];
    final min = kind?.min ?? const Size(120, 80);
    return Stack(clipBehavior: Clip.none, children: [
      Positioned.fill(
        child: MouseRegion(
          cursor: SystemMouseCursors.move,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => onSelect(),
            onPanStart: (_) {
              onSelect();
              // Dragged off the middle: it stays where it's put.
              if (kind?.bare ?? false) spec.options['center'] = false;
              // Start from where it's drawn (it may have been clamped).
              spec
                ..x = rect.left
                ..y = rect.top;
            },
            onPanUpdate: (d) {
              spec
                ..x = (spec.x + d.delta.dx).clamp(0.0, area.width - spec.w)
                ..y = (spec.y + d.delta.dy).clamp(0.0, area.height - spec.h);
              store.changed();
            },
            onPanEnd: (_) {
              spec
                ..x = _DesktopWidgetsState._snap(spec.x).clamp(0.0, area.width - spec.w)
                ..y = _DesktopWidgetsState._snap(spec.y).clamp(0.0, area.height - spec.h);
              store.changed();
            },
            child: WidgetHost(spec: spec, place: WidgetPlace.desktop, solid: true, highlight: selected, interactive: false),
          ),
        ),
      ),
      // Remove and options, top-right.
      Positioned(
        top: -10,
        right: -10,
        child: Row(children: [
          if ((kind?.options ?? const []).isNotEmpty) _Bubble(icon: Icons.tune_rounded, tooltip: 'Options', onTap: onOptions),
          const SizedBox(width: 6),
          _Bubble(icon: Icons.close_rounded, tooltip: 'Remove', danger: true, onTap: () => store.remove(spec)),
        ]),
      ),
      // Resize, bottom-right.
      Positioned(
        right: 2,
        bottom: 2,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeDownRight,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) {
              onSelect();
              spec
                ..w = rect.width
                ..h = rect.height;
            },
            onPanUpdate: (d) {
              spec
                ..w = (spec.w + d.delta.dx).clamp(min.width, area.width - spec.x)
                ..h = (spec.h + d.delta.dy).clamp(min.height, area.height - spec.y);
              store.changed();
            },
            onPanEnd: (_) {
              spec
                ..w = _DesktopWidgetsState._snap(spec.w).clamp(min.width, area.width - spec.x)
                ..h = _DesktopWidgetsState._snap(spec.h).clamp(min.height, area.height - spec.y);
              store.changed();
            },
            child: SizedBox(width: 22, height: 22, child: CustomPaint(painter: _Grip(selected ? p.accent : p.dimText))),
          ),
        ),
      ),
    ]);
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.icon, required this.tooltip, required this.onTap, this.danger = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: danger ? p.negative : p.accent,
              shape: BoxShape.circle,
              boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 6, offset: Offset(0, 2))],
            ),
            child: Icon(icon, size: 15, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.onAdd, required this.onDone});
  final VoidCallback onAdd, onDone;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: p.rim),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(width: 10),
        Text('Editing widgets', style: TextStyle(color: p.dimText)),
        const SizedBox(width: 14),
        FilledButton.tonalIcon(onPressed: onAdd, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add widget')),
        const SizedBox(width: 6),
        FilledButton(onPressed: onDone, child: const Text('Done')),
      ]),
    );
  }
}

/// Edit mode's backdrop: the windows dimmed (not under the cards, which
/// sit on their own glass), and a faint dot grid.
class _Backdrop extends CustomPainter {
  _Backdrop(this.cards, this.accent);
  final List<Rect> cards;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    for (final r in cards) {
      dim.addRRect(RRect.fromRectAndRadius(r, const Radius.circular(widgetRadius)));
    }
    canvas.drawPath(dim, Paint()..color = const Color(0x8C000000));
    final dot = Paint()..color = accent.withValues(alpha: 0.18);
    for (var y = _grid * 4; y < size.height; y += _grid * 4) {
      for (var x = _grid * 4; x < size.width; x += _grid * 4) {
        final at = Offset(x, y);
        if (cards.any((r) => r.contains(at))) continue;
        canvas.drawCircle(at, 1, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_Backdrop old) => true;
}

class _Grip extends CustomPainter {
  _Grip(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final k in [0.35, 0.65]) {
      canvas.drawLine(Offset(size.width * k, size.height - 4), Offset(size.width - 4, size.height * k), p);
    }
  }

  @override
  bool shouldRepaint(_Grip old) => old.color != color;
}
