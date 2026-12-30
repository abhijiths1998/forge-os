// Lattice's column letters and row numbers, around the sheet: LibreOffice
// says where each ends; a click selects, dragging an edge resizes, a double
// click on an edge fits it to its contents.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/session.dart';
import '../doc/sheet_ops.dart';
import 'dialogs.dart';
import 'doc_view.dart';

const headerHeight = 22.0, headerWidth = 46.0;

/// A column or row: its label and where it starts and ends, in twips.
class Band {
  const Band(this.label, this.start, this.end);
  final String label;
  final double start, end;
}

/// The bands in LibreOffice's answer. Each entry's `size` is where it ends, in
/// pixels of the tiles' zoom; the first says only where the list begins.
List<Band> bands(Object? list, double twipsPerPixel) {
  if (list is! List) return const [];
  final out = <Band>[];
  double? from;
  for (final e in list) {
    if (e is! Map) continue;
    final end = double.tryParse('${e['size']}');
    if (end == null) continue;
    if (from != null) out.add(Band('${e['text']}', from * twipsPerPixel, end * twipsPerPixel));
    from = end;
  }
  return out;
}

class SheetFrame extends StatefulWidget {
  const SheetFrame({super.key, required this.session, required this.view, required this.palette, required this.child});

  final DocSession session;
  final ViewState view;
  final ForgePalette palette;
  final Widget child;

  @override
  State<SheetFrame> createState() => _SheetFrameState();
}

class _SheetFrameState extends State<SheetFrame> {
  List<Band> _columns = const [], _rows = const [];
  // The frozen ones, which stay at the start of the strips.
  List<Band> _heldColumns = const [], _heldRows = const [];
  String _asked = '';
  Timer? _wait;
  bool _busy = false;
  int? _resizing;
  double _to = 0;

  DocSession get s => widget.session;
  ViewState get v => widget.view;

  @override
  void initState() {
    super.initState();
    s.addListener(_stale);
    v.addListener(_stale);
    _stale();
  }

  @override
  void dispose() {
    _wait?.cancel();
    s.removeListener(_stale);
    v.removeListener(_stale);
    super.dispose();
  }

  void _stale() {
    _wait ??= Timer(const Duration(milliseconds: 40), _ask);
    if (mounted) setState(() {});
  }

  Future<void> _ask() async {
    _wait = null;
    if (!mounted || v.size.isEmpty || _busy) return;
    final k = v.scale;
    final x = (v.scroll.dx / k).floor(), y = (v.scroll.dy / k).floor();
    final w = (v.size.width / k).ceil(), h = (v.size.height / k).ceil();
    // Widths and heights change with the sheet's size, which is in the key.
    final fc = s.frozenColumns, fr = s.frozenRows;
    final key = '$x $y $w $h ${v.tileTwips} ${s.part} ${s.width} ${s.height} $fc $fr';
    if (key == _asked) return;
    _busy = true;
    try {
      final text = await s.engine.values('.uno:ViewRowColumnHeaders?x=$x&y=$y&width=$w&height=$h');
      final j = jsonDecode(text) as Map<String, dynamic>;
      final unit = v.tileTwips / 512;
      var heldColumns = <Band>[], heldRows = <Band>[];
      if (fc > 0 || fr > 0) {
        final top = jsonDecode(await s.engine.values('.uno:ViewRowColumnHeaders?x=0&y=0&width=$w&height=$h')) as Map<String, dynamic>;
        heldColumns = bands(top['columns'], unit).take(fc).toList();
        heldRows = bands(top['rows'], unit).take(fr).toList();
      }
      _asked = key;
      if (mounted) {
        setState(() {
          _columns = bands(j['columns'], unit);
          _rows = bands(j['rows'], unit);
          _heldColumns = heldColumns;
          _heldRows = heldRows;
        });
        v.freeze(Size(heldColumns.isEmpty ? 0 : heldColumns.last.end, heldRows.isEmpty ? 0 : heldRows.last.end));
      }
    } catch (_) {
      // Asked again at the next change.
    } finally {
      _busy = false;
    }
  }

  void _select(Band b, bool column) {
    final range = column ? '${b.label}1:${b.label}1048576' : 'A${b.label}:XFD${b.label}';
    s.look('.uno:GoToCell', {'ToPoint': ('string', range)});
  }

  /// What a right click on a column's or row's head offers.
  Future<void> _menu(bool column, Band b, Offset at) async {
    final p = widget.palette;
    final what = column ? 'columns' : 'rows';
    PopupMenuItem<String> item(String value, String label) =>
        PopupMenuItem(value: value, height: 34, child: Text(label, style: TextStyle(fontSize: 13, color: p.text)));
    final choice = await showMenu<String>(
      context: context,
      color: p.surface,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        item('insert', column ? 'Insert columns left' : 'Insert rows above'),
        item('delete', 'Delete $what'),
        const PopupMenuDivider(height: 6),
        item('hide', 'Hide $what'),
        item('show', 'Show hidden $what'),
        const PopupMenuDivider(height: 6),
        item('size', column ? 'Column width…' : 'Row height…'),
        item('fit', column ? 'Fit width to contents' : 'Fit height to contents'),
      ],
    );
    if (choice == null || s.closed || !mounted) return;
    switch (choice) {
      case 'insert':
        s.run(column ? '.uno:InsertColumnsBefore' : '.uno:InsertRowsBefore');
      case 'delete':
        s.run(column ? '.uno:DeleteColumns' : '.uno:DeleteRows');
      case 'hide' || 'show':
        hideBands(s.engine, columns: column, hide: choice == 'hide');
        s.touched();
      case 'size':
        final typed = await prompt(context, p, column ? 'Column width' : 'Row height', ['Millimetres'],
            initial: [((b.end - b.start) * 25.4 / 1440).toStringAsFixed(1)]);
        final mm = double.tryParse(typed?.first.trim().replaceAll(',', '.') ?? '');
        if (mm == null || s.closed) return;
        _size(column, (mm * 100).round());
      case 'fit':
        _fit(column);
    }
    _asked = '';
    _stale();
  }

  /// [hundredths] of a millimetre, for the columns or rows that are selected.
  void _size(bool column, int hundredths) => s.run(column ? '.uno:ColumnWidth' : '.uno:RowHeight',
      {column ? 'ColumnWidth' : 'RowHeight': ('unsigned short', hundredths.clamp(100, 60000))});

  void _fit(bool column) =>
      s.run(column ? '.uno:SetOptimalColumnWidthDirect' : '.uno:SetOptimalRowHeight', column ? null : {'RowHeight': ('unsigned short', 0)});

  /// The band whose far edge is within reach of [at] (twips).
  int? _edge(List<Band> list, double at) {
    for (var i = 0; i < list.length; i++) {
      if ((list[i].end - at).abs() * v.scale < 5) return i;
    }
    return null;
  }

  Widget _strip(bool column) {
    final p = widget.palette;
    final scrolled = column ? _columns : _rows, held = column ? _heldColumns : _heldRows;
    final frozen = column ? v.frozen.width : v.frozen.height;
    final scroll = column ? v.scroll.dx : v.scroll.dy;
    // The frozen ones, then those in sight past them.
    final list = frozen == 0
        ? scrolled
        : [...held, for (final b in scrolled) if (b.end * v.scale - scroll > frozen && !held.any((h) => h.label == b.label)) b];
    double twips(Offset local) {
      final at = column ? local.dx : local.dy;
      return (at < frozen ? at : at + scroll) / v.scale;
    }
    final selected = s.cell;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) {
        final at = twips(d.localPosition);
        if (_edge(list, at) != null) return;
        for (final b in list) {
          if (at >= b.start && at < b.end) _select(b, column);
        }
      },
      onSecondaryTapUp: (d) async {
        final at = twips(d.localPosition);
        final b = list.where((b) => at >= b.start && at < b.end).firstOrNull;
        if (b == null) return;
        // Right-clicking inside what is selected keeps it, as Excel does.
        final c = s.cell;
        if (c == null || !(column ? b.start < c.right - 1 && b.end > c.left + 1 : b.start < c.bottom - 1 && b.end > c.top + 1)) {
          _select(b, column);
        }
        await _menu(column, b, d.globalPosition);
      },
      onDoubleTapDown: (d) {
        final i = _edge(list, twips(d.localPosition));
        if (i == null) return;
        _select(list[i], column);
        _fit(column);
        _asked = '';
      },
      onPanDown: (d) => _resizing = _edge(list, twips(d.localPosition)),
      onPanUpdate: (d) {
        if (_resizing != null) setState(() => _to = twips(d.localPosition));
      },
      onPanEnd: (_) {
        final i = _resizing;
        if (i != null && i < list.length && _to > 0) {
          // Twips to hundredths of a millimetre.
          _select(list[i], column);
          _size(column, ((_to - list[i].start) * 2540 / 1440).round());
          _asked = '';
          _stale();
        }
        _resizing = null;
        _to = 0;
      },
      child: MouseRegion(
        cursor: column ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
        child: CustomPaint(
          size: Size.infinite,
          painter: _Headers(list, column, scroll, frozen, v.scale, p, selected, _resizing == null || _to == 0 ? null : _to),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: headerHeight,
        child: Row(children: [
          SizedBox(
            width: headerWidth,
            child: Semantics(
              button: true,
              label: 'Select all',
              child: InkWell(onTap: () => s.look('.uno:SelectAll'), child: Icon(Icons.select_all_rounded, size: 14, color: widget.palette.dimText)),
            ),
          ),
          Expanded(child: ClipRect(child: _strip(true))),
        ]),
      ),
      Expanded(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(width: headerWidth, child: ClipRect(child: _strip(false))),
          Expanded(child: widget.child),
        ]),
      ),
    ]);
  }
}

class _Headers extends CustomPainter {
  _Headers(this.list, this.column, this.scroll, this.frozen, this.scale, this.palette, this.selected, this.drag);

  final List<Band> list;
  final bool column;
  final double scroll, frozen, scale;
  final ForgePalette palette;
  final Rect? selected;
  final double? drag;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()..color = palette.dimText.withValues(alpha: 0.35);
    int number(Band b) => column ? columnNumber(b.label) : int.tryParse(b.label) ?? 0;
    var before = 0;
    for (final b in list) {
      // Where some are hidden, two lines, as Excel marks it.
      final empty = (b.end - b.start) * scale < 1;
      final skipped = empty || (before == 0 ? b.start == 0 && number(b) > 1 : number(b) > before + 1);
      before = number(b);
      if (skipped) {
        final at = b.start * scale - (b.end * scale <= frozen + 0.5 ? 0 : scroll);
        final mark = Paint()
          ..color = palette.accent
          ..strokeWidth = 1.5;
        for (final d in [at + 1, at + 4]) {
          canvas.drawLine(column ? Offset(d, 3) : Offset(3, d), column ? Offset(d, size.height - 3) : Offset(size.width - 3, d), mark);
        }
      }
      final still = b.end * scale <= frozen + 0.5;
      var from = b.start * scale - (still ? 0 : scroll);
      final to = b.end * scale - (still ? 0 : scroll);
      // Partly behind the frozen ones: only what shows.
      if (!still && from < frozen) from = frozen;
      final r = column ? Rect.fromLTRB(from, 0, to, size.height) : Rect.fromLTRB(0, from, size.width, to);
      final c = selected;
      final on = c != null && (column ? b.start < c.right - 1 && b.end > c.left + 1 : b.start < c.bottom - 1 && b.end > c.top + 1);
      if (on) canvas.drawRect(r, Paint()..color = palette.accent.withValues(alpha: 0.3));
      canvas.drawLine(column ? Offset(to, 3) : Offset(3, to), column ? Offset(to, size.height) : Offset(size.width, to), line);
      final text = TextPainter(
        text: TextSpan(text: b.label, style: TextStyle(fontSize: 11, color: on ? palette.text : palette.dimText, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
        textDirection: TextDirection.ltr,
      )..layout();
      if (text.width < r.width && text.height < r.height + 4) text.paint(canvas, r.center - Offset(text.width / 2, text.height / 2));
    }
    if (drag != null) {
      final at = drag! * scale - scroll;
      canvas.drawLine(column ? Offset(at, 0) : Offset(0, at), column ? Offset(at, size.height) : Offset(size.width, at), Paint()..color = palette.accent..strokeWidth = 2);
    }
  }

  @override
  bool shouldRepaint(_Headers old) => true;
}
