// The page itself: the engine's tiles laid out, the cursor and selections
// drawn over them, and the pointer and keyboard passed on. Scrolling and
// zoom are ours; the engine is told what is in view.
import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/keys.dart';
import '../doc/deck_session.dart';
import '../doc/session.dart';
import '../doc/sheet_uno.dart';
import 'sheet_list.dart';
import '../engine/engine.dart';

/// Zoom and scroll of one tab, and the view's size, kept when it is not shown.
class ViewState extends ChangeNotifier {
  double zoom = 1;
  Offset scroll = Offset.zero;
  Size size = Size.zero;
  double dpr = 1;

  /// A sheet's frozen columns and rows, in twips; the headers work it out.
  Size frozenTwips = Size.zero;
  bool fitted = false;

  /// The zoom a slide was last fitted at: while it is still that, it is fitted
  /// again when the room changes, as when a panel opens beside it.
  double? fit;

  /// Twips across one 512 px tile.
  int get tileTwips => max(32, (512 * 1440 / (96 * zoom * dpr)).round());

  /// Logical pixels per twip.
  double get scale => 512 / (tileTwips * dpr);

  /// The frozen band on screen; none that would leave no room to scroll in.
  Size get frozen {
    final f = frozenTwips * scale;
    return Size(f.width < size.width - 80 ? f.width : 0, f.height < size.height - 60 ? f.height : 0);
  }

  void freeze(Size twips) {
    if (twips == frozenTwips) return;
    frozenTwips = twips;
    notifyListeners();
  }

  void setZoom(double z, {Offset? around}) {
    final old = scale;
    final at = around ?? size.center(Offset.zero);
    zoom = z.clamp(0.25, 5.0);
    scroll = (scroll + at) * (scale / old) - at;
    notifyListeners();
  }

  void scrollTo(Offset o) {
    scroll = o;
    notifyListeners();
  }
}

class DocView extends StatefulWidget {
  const DocView({super.key, required this.session, required this.view, required this.palette, required this.focus, this.onContextMenu});

  final DocSession session;
  final ViewState view;
  final ForgePalette palette;
  final FocusNode focus;
  final void Function(Offset global)? onContextMenu;

  @override
  State<DocView> createState() => _DocViewState();
}

class _DocViewState extends State<DocView> {
  Timer? _blink;
  bool _cursorOn = true;
  int _clicks = 0;
  DateTime _lastClick = DateTime(0);
  Offset _lastClickAt = Offset.zero;
  int _buttons = 0;
  Rect? _lastCursor;
  Rect? _lastCell;
  List<Object>? _sent;

  /// The graphic handle being dragged, as its place on a 3x3 grid.
  Offset? _handle;
  Offset? _handleTo;

  DocSession get s => widget.session;
  ViewState get v => widget.view;

  /// A sheet has no edge of its own around it.
  double get _margin => s.kind == DocKind.sheet ? 0 : 24;

  /// A text page that fits, though not with its margins: nothing to scroll
  /// sideways to, so the margins give way.
  bool get _fitsAcross => s.kind == DocKind.text && s.width * v.scale <= v.size.width;

  Size get _content {
    final k = v.scale;
    var w = s.width * k + 2 * _margin, h = s.height * k + 2 * _margin;
    // Room to go on past the last used cell.
    if (s.kind == DocKind.sheet) (w, h) = (w + v.size.width, h + v.size.height);
    if (_fitsAcross) w = min(w, v.size.width);
    return Size(w, h);
  }

  Offset get _origin {
    final spare = v.size.width - s.width * v.scale - 2 * _margin;
    final centred = s.kind != DocKind.sheet && (spare > 0 || _fitsAcross) ? spare / 2 : 0.0;
    var vertical = 0.0;
    if (s.kind == DocKind.slides && v.size.height > _content.height) vertical = (v.size.height - _content.height) / 2;
    return Offset(_margin + centred, _margin + vertical) - v.scroll;
  }

  @override
  void initState() {
    super.initState();
    s.addListener(_changed);
    v.addListener(_changed);
    _blink = Timer.periodic(const Duration(milliseconds: 530), (_) {
      if (s.cursorVisible && widget.focus.hasFocus && widget.palette.motion) setState(() => _cursorOn = !_cursorOn);
    });
  }

  @override
  void didUpdateWidget(DocView old) {
    super.didUpdateWidget(old);
    if (old.session != s || old.view != v) {
      old.session.removeListener(_changed);
      old.view.removeListener(_changed);
      s.addListener(_changed);
      v.addListener(_changed);
      _sent = null;
    }
  }

  @override
  void dispose() {
    _blink?.cancel();
    s.removeListener(_changed);
    v.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (s.cursor != _lastCursor) {
      _lastCursor = s.cursor;
      _cursorOn = true;
      if (s.editPart == null || s.editPart == s.part) _follow(s.cursor);
    }
    if (s.cell != _lastCell) {
      _lastCell = s.cell;
      _follow(s.cell);
    }
    setState(() {});
  }

  /// Keeps the cursor or cell in sight as it moves.
  void _follow(Rect? twips) {
    if (twips == null || v.size.isEmpty) return;
    final k = v.scale;
    final r = Rect.fromLTWH(twips.left * k, twips.top * k, twips.width * k, twips.height * k).shift(Offset(_margin, _margin));
    var x = v.scroll.dx, y = v.scroll.dy;
    final f = v.frozen;
    // What is frozen is always in sight; the rest hides behind it.
    if (r.top >= f.height) {
      if (r.top < y + f.height) y = r.top - f.height - 8;
      if (r.bottom > y + v.size.height) y = r.bottom - v.size.height + 8;
    }
    if (r.left >= f.width) {
      if (r.left < x + f.width) x = r.left - f.width - 8;
      if (r.right > x + v.size.width) x = min(r.right - v.size.width + 8, r.left - f.width - 8);
    }
    if (x != v.scroll.dx || y != v.scroll.dy) v.scroll = _clamp(Offset(x, y));
  }

  Offset _clamp(Offset o) {
    final c = _content;
    return Offset(o.dx.clamp(0.0, max(0.0, c.width - v.size.width)), o.dy.clamp(0.0, max(0.0, c.height - v.size.height)));
  }

  void _tell() {
    final k = v.scale * v.dpr; // physical pixels per twip
    final o = -_origin * v.dpr;
    final f = v.frozen * v.dpr;
    final next = <int>[v.tileTwips, max(0, o.dx.floor()), max(0, o.dy.floor()), (v.size.width * v.dpr).ceil(), (v.size.height * v.dpr).ceil(), f.width.ceil(), f.height.ceil(), s.part, s.engine.pid];
    assert(k > 0);
    if (_sent != null && List.generate(next.length, (i) => next[i] == _sent![i]).every((same) => same)) return;
    _sent = next;
    s.engine.view(v.tileTwips, next[1], next[2], next[3], next[4], next[5], next[6]);
  }

  /// Where on the document [local] is; a frozen band has not scrolled.
  Offset _twips(Offset local) {
    final o = _origin, f = v.frozen;
    return Offset(local.dx - (local.dx < f.width ? 0 : o.dx), local.dy - (local.dy < f.height ? 0 : o.dy)) / v.scale;
  }

  /// What was held down, and when it was, for a click that waited its turn.
  ({int modifiers, DateTime at})? _asWas;

  /// A click goes to the page in its turn (see [DocSession.input]).
  void _inTurn(void Function() click) {
    if (!s.holding) return click();
    final was = (modifiers: _modifiers, at: DateTime.now());
    s.input(() {
      if (!mounted) return;
      _asWas = was;
      click();
      _asWas = null;
    });
  }

  int get _modifiers {
    if (_asWas != null) return _asWas!.modifiers;
    final k = HardwareKeyboard.instance;
    return (k.isShiftPressed ? shiftMask : 0) | (k.isControlPressed ? ctrlMask : 0) | (k.isAltPressed ? altMask : 0);
  }

  /// The eight points around a selected object, and its corners' opposites.
  List<(Offset, Offset)> _handles() {
    final g = s.graphic;
    if (g == null) return [];
    final k = v.scale;
    final r = Rect.fromLTWH(g.left * k, g.top * k, g.width * k, g.height * k).shift(_origin);
    return [
      for (final dy in const [0.0, 0.5, 1.0])
        for (final dx in const [0.0, 0.5, 1.0])
          if (dx != 0.5 || dy != 0.5) (Offset(r.left + r.width * dx, r.top + r.height * dy), Offset(g.left + g.width * dx, g.top + g.height * dy)),
    ];
  }

  void _down(PointerDownEvent e) {
    widget.focus.requestFocus();
    // The list's arrow is pressed, not the cell under it.
    if (s.listArrow?.contains(e.localPosition) ?? false) return;
    // A scrollbar is being taken hold of, not what is under it.
    final at = e.localPosition, c = _content;
    if ((c.height > v.size.height + 1 && at.dx > v.size.width - 14) || (c.width > v.size.width + 1 && at.dy > v.size.height - 14)) return;
    if (e.buttons & kSecondaryMouseButton != 0) {
      // LibreOffice answers with what its menu would hold here (spelling
      // suggestions, table and picture commands); we show it as ours.
      final at = _twips(e.localPosition);
      widget.onContextMenu?.call(e.position);
      _mouse(0, at, 1, 4);
      _mouse(1, at, 1, 4);
      return;
    }
    _buttons = e.buttons & kMiddleMouseButton != 0 ? 2 : 1;
    for (final (screen, twips) in _handles()) {
      if ((screen - e.localPosition).distance < 8) {
        _handle = twips;
        s.engine.send(['gsel', 0, twips.dx.round(), twips.dy.round()]);
        return;
      }
    }
    final now = _asWas?.at ?? DateTime.now();
    _clicks = now.difference(_lastClick) < kDoubleTapTimeout && (e.localPosition - _lastClickAt).distance < 6 ? _clicks % 3 + 1 : 1;
    _lastClick = now;
    _lastClickAt = e.localPosition;
    _fill = null;
    final pressed = _twips(e.localPosition);
    final corner = s.selection.isEmpty ? s.cell : s.selection.reduce((a, b) => a.expandToInclude(b));
    if (s.kind == DocKind.sheet && _buttons == 1 && corner != null && (corner.bottomRight - pressed).distance * v.scale < 7) {
      _fill = (box: corner, source: fillSource(s.engine).then<({int columns, int rows, bool plain})?>((f) => f, onError: (_) => null));
    }
    final clicks = _clicks, buttons = _buttons;
    if (s.kind == DocKind.slides && s.typing && clicks == 1 && buttons == 1 && _modifiers == 0) {
      // First out of where the words are going, then the press; and what
      // follows it waits for both.
      unawaited(s.leaveFor(pressed));
      s.first(() => _mouse(0, pressed, clicks, buttons, 0));
    } else {
      _mouse(0, pressed, clicks, buttons);
    }
  }

  /// A drag that began on the fill handle: from what, and what is in it.
  ({Rect box, Future<({int columns, int rows, bool plain})?> source})? _fill;

  void _mouse(int type, Offset at, int count, int buttons, [int? modifiers]) =>
      // Ctrl on the fill handle is read when it is let go.
      s.engine.mouse(type, at.dx.round(), at.dy.round(), count, buttons, modifiers ?? (_fill == null ? _modifiers : _modifiers & ~ctrlMask));

  /// Calc counts on from a single number and copies it with Ctrl; Excel, and
  /// so we, the other way about.
  Future<void> _filled(Offset to, int count, int buttons) async {
    final fill = _fill!;
    _fill = null;
    var modifiers = _modifiers;
    final from = await fill.source;
    final down = to.dy > fill.box.bottom || to.dy < fill.box.top;
    if (from != null && from.plain && (down ? from.rows : from.columns) == 1) modifiers ^= ctrlMask;
    _mouse(1, to, count, buttons, modifiers);
  }

  Offset? _dragFrom;

  void _move(PointerMoveEvent e) {
    if (_buttons == 0) return;
    if (_handle != null) {
      setState(() => _handleTo = e.localPosition);
      return;
    }
    _dragFrom ??= e.localPosition - e.delta;
    _mouse(2, _twips(e.localPosition), 1, _buttons);
    if (s.graphic != null) s.touched();
    // Dragging past an edge scrolls on.
    final p = e.localPosition;
    final d = Offset(p.dx < 0 ? p.dx : p.dx > v.size.width ? p.dx - v.size.width : 0,
        p.dy < 0 ? p.dy : p.dy > v.size.height ? p.dy - v.size.height : 0);
    if (d != Offset.zero) v.scrollTo(_clamp(v.scroll + d / 2));
  }

  void _up(PointerEvent e) {
    if (_buttons == 0) return;
    if (_handle != null) {
      final to = _twips(e.localPosition);
      s.engine.send(['gsel', 1, to.dx.round(), to.dy.round()]);
      s.touched();
      setState(() => _handle = _handleTo = null);
    } else if (_fill != null) {
      _filled(_twips(e.localPosition), _clicks, _buttons);
    } else {
      _mouse(1, _twips(e.localPosition), _clicks, _buttons);
      s.askIfChanged();
      if (e is PointerUpEvent && _clicks == 1 && _buttons == 1 && _modifiers == 0 && (e.localPosition - _lastClickAt).distance < 4) {
        s.clickedSlide(_twips(e.localPosition));
      }
    }
    _buttons = 0;
    _dragFrom = null;
  }

  void _signal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      if (HardwareKeyboard.instance.isControlPressed) {
        v.setZoom(v.zoom * (e.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1), around: e.localPosition);
        return;
      }
      var d = e.scrollDelta;
      if (HardwareKeyboard.instance.isShiftPressed) d = Offset(d.dy, d.dx);
      v.scrollTo(_clamp(v.scroll + d));
    } else if (e is PointerScaleEvent) {
      v.setZoom(v.zoom * e.scale, around: e.localPosition);
    }
  }

  Widget _scrollbar(Axis axis) {
    final c = _content;
    final vertical = axis == Axis.vertical;
    final total = vertical ? c.height : c.width, shown = vertical ? v.size.height : v.size.width;
    if (total <= shown + 1) return const SizedBox.shrink();
    final length = max(32.0, shown * shown / total);
    final at = (shown - length) * ((vertical ? v.scroll.dy : v.scroll.dx) / (total - shown)).clamp(0.0, 1.0);
    void drag(double d) {
      final by = d * (total - shown) / (shown - length);
      v.scrollTo(_clamp(v.scroll + (vertical ? Offset(0, by) : Offset(by, 0))));
    }

    return Positioned(
      right: vertical ? 2 : null,
      top: vertical ? at : null,
      left: vertical ? null : at,
      bottom: vertical ? null : 2,
      width: vertical ? 10 : length,
      height: vertical ? length : 10,
      child: GestureDetector(
        onVerticalDragUpdate: vertical ? (d) => drag(d.delta.dy) : null,
        onHorizontalDragUpdate: vertical ? null : (d) => drag(d.delta.dx),
        child: DecoratedBox(
          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(5)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return LayoutBuilder(builder: (context, box) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      v.size = box.biggest;
      v.dpr = dpr;
      if (s.width <= 0) return Center(child: CircularProgressIndicator(color: p.accent));
      final slide = s.kind == DocKind.slides;
      if (!v.fitted || slide && v.zoom == v.fit) {
        // A page wider than the window, or a slide, is fitted to it.
        v.fitted = true;
        final wide = (v.size.width - 48) / (s.width * 96 / 1440);
        if (s.kind == DocKind.slides) {
          final z = min(wide, (v.size.height - 48) / (s.height * 96 / 1440)).clamp(0.25, 3.0);
          if (z != v.zoom) v.scroll = Offset.zero;
          v.zoom = v.fit = z;
        } else if (s.kind == DocKind.text) {
          v.zoom = wide.clamp(0.25, 1.2);
        }
      }
      _tell();
      final origin = _origin;
      final k = v.scale;
      final current = v.tileTwips;
      final placed = s.tiles.placed.values.where((t) => t.part ~/ 1 == s.part).toList()
        // Another zoom's tiles stand in underneath until these arrive.
        ..sort((a, b) => (a.twips == current ? 1 : 0) - (b.twips == current ? 1 : 0));
      List<Widget> page(Offset origin) => [
            // Page white until the first picture of each place arrives.
            if (s.kind != DocKind.text)
              Positioned(left: origin.dx, top: origin.dy, width: s.kind == DocKind.sheet ? _content.width : s.width * k, height: _content.height - 2 * _margin, child: const ColoredBox(color: Colors.white)),
            for (final t in placed)
              Positioned(
                key: ValueKey(t.texture),
                left: origin.dx + t.col * t.twips * k,
                top: origin.dy + t.row * t.twips * k,
                width: t.twips * k,
                height: t.twips * k,
                child: Texture(textureId: t.texture, filterQuality: t.twips == current ? FilterQuality.none : FilterQuality.medium),
              ),
            Positioned.fill(
              child: CustomPaint(
                painter: _Overlay(
                  origin: origin,
                  scale: k,
                  accent: p.accent,
                  cursor: s.cursorVisible && _cursorOn && widget.focus.hasFocus ? s.cursor : null,
                  selection: s.selection,
                  graphic: s.graphic,
                  cell: s.cell,
                  handles: [for (final h in _handles()) h.$1],
                  drag: _handleTo,
                ),
              ),
            ),
          ];
      // A frozen band: the same page again, held still in one direction or both.
      final f = v.frozen;
      Widget held(Rect at, Offset shift) => Positioned.fromRect(
            rect: at,
            child: ClipRect(
              child: ColoredBox(
                color: Colors.white,
                child: Stack(children: page(shift - at.topLeft)),
              ),
            ),
          );
      final rule = p.dimText.withValues(alpha: 0.8);
      return Listener(
        onPointerDown: (e) => _inTurn(() => _down(e)),
        onPointerMove: (e) => _inTurn(() => _move(e)),
        onPointerUp: (e) => _inTurn(() => _up(e)),
        onPointerCancel: (e) => _inTurn(() => _up(e)),
        onPointerSignal: _signal,
        onPointerPanZoomUpdate: (e) => v.scrollTo(_clamp(v.scroll - e.panDelta)),
        child: MouseRegion(
          cursor: s.kind == DocKind.sheet ? SystemMouseCursors.cell : SystemMouseCursors.text,
          child: ClipRect(
            child: ColoredBox(
              color: p.dark ? const Color(0x66000000) : const Color(0x22000000),
              child: Stack(children: [
                ...page(origin),
                if (f.height > 0) held(Rect.fromLTWH(f.width, 0, v.size.width - f.width, f.height), Offset(origin.dx, 0)),
                if (f.width > 0) held(Rect.fromLTWH(0, f.height, f.width, v.size.height - f.height), Offset(0, origin.dy)),
                if (f.width > 0 && f.height > 0) held(Offset.zero & f, Offset.zero),
                if (f.height > 0) Positioned(left: 0, right: 0, top: f.height - 0.5, height: 1.5, child: ColoredBox(color: rule)),
                if (f.width > 0) Positioned(top: 0, bottom: 0, left: f.width - 0.5, width: 1.5, child: ColoredBox(color: rule)),
                if (s.kind == DocKind.sheet && s.cell != null)
                  ListArrow(
                    key: ValueKey(s),
                    session: s,
                    palette: p,
                    focus: widget.focus,
                    cell: Rect.fromLTWH(s.cell!.left * k, s.cell!.top * k, s.cell!.width * k, s.cell!.height * k)
                        .shift(Offset(s.cell!.left * k < f.width ? 0 : origin.dx, s.cell!.top * k < f.height ? 0 : origin.dy)),
                  ),
                _scrollbar(Axis.vertical),
                _scrollbar(Axis.horizontal),
              ]),
            ),
          ),
        ),
      );
    });
  }
}

class _Overlay extends CustomPainter {
  _Overlay({required this.origin, required this.scale, required this.accent, this.cursor, required this.selection, this.graphic, this.cell, required this.handles, this.drag});

  final Offset origin;
  final double scale;
  final Color accent;
  final Rect? cursor, graphic, cell;
  final List<Rect> selection;
  final List<Offset> handles;
  final Offset? drag;

  Rect _at(Rect r) => Rect.fromLTWH(r.left * scale, r.top * scale, r.width * scale, r.height * scale).shift(origin);

  @override
  void paint(Canvas canvas, Size size) {
    final wash = Paint()..color = accent.withValues(alpha: 0.28);
    for (final r in selection) {
      canvas.drawRect(_at(r), wash);
    }
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = accent;
    if (cell != null) canvas.drawRect(_at(cell!), line);
    if (graphic != null) {
      canvas.drawRect(_at(graphic!), line..strokeWidth = 1);
      for (final h in handles) {
        canvas.drawCircle(h, 4.5, Paint()..color = Colors.white);
        canvas.drawCircle(h, 4.5, line..strokeWidth = 1.5);
      }
      if (drag != null) canvas.drawCircle(drag!, 5, Paint()..color = accent);
    }
    if (cursor != null) {
      final r = _at(cursor!);
      canvas.drawRect(Rect.fromLTWH(r.left, r.top, 1.5, r.height), Paint()..color = Colors.black);
    }
  }

  @override
  bool shouldRepaint(_Overlay old) => true;
}
