// The glass under what pops up is hearth-comp's. A panel wrapped in a
// GlassSurface tells it where it is at rest; the compositor draws the glass,
// animates glass and content together and clips the content to the pane.
// Here the panel is just laid out at its final size and painted.
//
// Order matters: a new panel stays unpainted until the compositor has
// answered for it, so its content can never show without its glass.

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;

/// One number per panel that can be on screen.
abstract final class PaneId {
  static const launcher = 1, shortcuts = 2, quickSettings = 3, notifications = 4, power = 5, dockMenu = 6, board = 7, gallery = 8, options = 9, osd = 10, calendar = 11, inUse = 12, focusAsk = 13, start = 14, apps = 15, appsSearch = 16;
  static int toast(int notification) => 1000 + notification % 1000000;
}

typedef PaneSender = Future<void> Function(int seq, List<bridge.GlassPane> panes);

/// What is on screen, told to hearth-comp whenever it changes.
class Panes {
  /// Replaced by tests.
  static PaneSender sender = _send;

  static Future<void> _send(int seq, List<bridge.GlassPane> panes) async {
    await bridge.compRequest(req: bridge.Request.panes(seq: BigInt.from(seq), panes: panes));
  }

  static final _panes = <Object, bridge.GlassPane>{};
  static final _answered = <Object>{};
  static int _seq = 0;
  static bool _dirty = false, _sending = false;

  /// Ticks when the compositor has answered for something new.
  static final changes = ValueNotifier<int>(0);

  static bool answered(Object owner) => _answered.contains(owner);

  /// The app launcher's veil goes first: hearth-comp draws the later panes
  /// over the earlier, and the search box lies on the veil.
  static List<bridge.GlassPane> get current => [
        ..._panes.values.where((p) => p.id == PaneId.apps),
        ..._panes.values.where((p) => p.id != PaneId.apps),
      ];

  static void put(Object owner, bridge.GlassPane pane) {
    if (_panes[owner] == pane) return;
    _panes[owner] = pane;
    _flush();
  }

  static void remove(Object owner) {
    _answered.remove(owner);
    if (_panes.remove(owner) != null) _flush();
  }

  @visibleForTesting
  static void reset() {
    _panes.clear();
    _answered.clear();
    _dirty = _sending = false;
    sender = _send;
  }

  /// One message at a time, always the whole list as it is now: a later one
  /// can't be overtaken by an earlier one.
  static void _flush() {
    _dirty = true;
    if (_sending) return;
    _sending = true;
    scheduleMicrotask(() async {
      while (_dirty) {
        _dirty = false;
        final owners = [..._panes.keys];
        try {
          await sender(++_seq, current);
        } catch (e) {
          // Paint anyway: content without glass beats nothing.
          debugPrint('panes: $e');
        }
        var more = false;
        for (final o in owners) {
          if (_panes.containsKey(o)) more = _answered.add(o) || more;
        }
        if (more) changes.value++;
      }
      _sending = false;
    });
  }
}

/// Whether the panels below are open, and whether their content shows.
class PaneScope extends InheritedWidget {
  const PaneScope({super.key, required this.open, this.content = true, required super.child});
  final bool open;
  final bool content;

  static PaneScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PaneScope>();

  @override
  bool updateShouldNotify(PaneScope old) => open != old.open || content != old.content;
}

/// A panel on the compositor's glass. Its size and place are the child's.
class GlassSurface extends StatefulWidget {
  const GlassSurface({super.key, required this.id, required this.radius, this.origin = Alignment.center, required this.child});
  final int id;
  final double radius;

  /// What it grows from.
  final Alignment origin;
  final Widget child;

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface> {
  bool _open = true, _content = true;
  Rect? _rect;

  void _answered() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    Panes.changes.addListener(_answered);
  }

  @override
  void dispose() {
    Panes.changes.removeListener(_answered);
    Panes.remove(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(GlassSurface old) {
    super.didUpdateWidget(old);
    _publish();
  }

  void _publish() {
    final r = _rect;
    if (r == null) return;
    Panes.put(
      this,
      bridge.GlassPane(
        id: widget.id,
        rect: bridge.Rect(x: r.left.round(), y: r.top.round(), w: r.width.round(), h: r.height.round()),
        radius: widget.radius.round(),
        thickness: bridge.GlassThickness.thick,
        originX: (widget.origin.x + 1) / 2,
        originY: (widget.origin.y + 1) / 2,
        open: _open,
        content: _content,
      ),
    );
  }

  void _measured(Rect rect) {
    // A surface the compositor has not yet given its size may be a 1x1 corner:
    // nothing laid out in that says where anything is.
    if (!mounted || MediaQuery.sizeOf(context).shortestSide <= 2) return;
    _rect = rect;
    _publish();
  }

  @override
  Widget build(BuildContext context) {
    final scope = PaneScope.maybeOf(context);
    final open = scope?.open ?? true, content = scope?.content ?? true;
    if (open != _open || content != _content) {
      _open = open;
      _content = content;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _publish();
      });
    }
    return _Measure(
      onRect: _measured,
      child: Opacity(opacity: Panes.answered(this) && _content ? 1 : 0, child: widget.child),
    );
  }
}

/// Says where its child is on the surface after each frame that painted it.
class _Measure extends SingleChildRenderObjectWidget {
  const _Measure({required this.onRect, required super.child});
  final ValueChanged<Rect> onRect;

  @override
  _MeasureBox createRenderObject(BuildContext context) => _MeasureBox(onRect);

  @override
  void updateRenderObject(BuildContext context, _MeasureBox box) => box.onRect = onRect;
}

class _MeasureBox extends RenderProxyBox {
  _MeasureBox(this.onRect);
  ValueChanged<Rect> onRect;
  bool _asked = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_asked) return;
    _asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _asked = false;
      if (!attached || !hasSize) return;
      onRect(localToGlobal(Offset.zero) & size);
    });
  }
}
