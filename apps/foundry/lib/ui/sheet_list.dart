// The arrow beside a cell that takes its entries from a list, and the list.
// LibreOffice draws none of its own for us.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/session.dart';
import '../doc/sheet_ops.dart';
import '../doc/sheet_uno.dart';
import '../engine/engine.dart';

class ListArrow extends StatefulWidget {
  const ListArrow({super.key, required this.session, required this.palette, required this.cell, required this.focus});

  final DocSession session;
  final ForgePalette palette;

  /// The selected cell on screen, within the page's view.
  final Rect cell;

  /// The page's, to go back to.
  final FocusNode focus;

  @override
  State<ListArrow> createState() => _ListArrowState();
}

class _ListArrowState extends State<ListArrow> {
  var _choices = const <String>[];
  String _asked = '';
  Timer? _wait;

  DocSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.openList = _open;
  }

  @override
  void dispose() {
    _wait?.cancel();
    if (s.openList == _open) {
      s.openList = null;
      s.listArrow = null;
    }
    super.dispose();
  }

  /// Asks once the cursor has rested on a cell, and again when rules change.
  void _look() {
    final now = '${s.part}:${s.cellAddress}:${s.ruleStamp}';
    if (now == _asked || s.cursorVisible) return;
    _asked = now;
    _choices = const [];
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 120), () async {
      final at = CellRange.parse(s.cellAddress);
      if (at == null || s.closed) return;
      try {
        final found = await listChoices(s.engine, at);
        if (mounted && now == _asked) setState(() => _choices = found);
      } on StepError {
        // No list to offer.
      }
    });
  }

  bool _open() {
    if (_choices.isEmpty || !mounted) return false;
    final box = context.findRenderObject() as RenderBox;
    final at = box.localToGlobal(Offset(0, box.size.height));
    final p = widget.palette;
    showMenu<String>(
      context: context,
      color: p.surface,
      position: RelativeRect.fromLTRB(at.dx + box.size.width - widget.cell.width - box.size.width, at.dy, at.dx, at.dy),
      constraints: BoxConstraints(minWidth: widget.cell.width.clamp(120, 400), maxWidth: 400, maxHeight: 320),
      items: [
        for (final c in _choices) PopupMenuItem<String>(value: c, height: 32, child: Text(c, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: p.text))),
      ],
    ).then((picked) {
      widget.focus.requestFocus();
      if (picked == null || s.closed) return;
      // Words from a document are never made a formula.
      s.engine.uno('.uno:EnterString', {'StringName': ('string', picked.startsWith('=') ? "'$picked" : picked)});
      s.touched();
    });
    return true;
  }

  @override
  Widget build(BuildContext context) {
    _look();
    if (_choices.isEmpty) {
      s.listArrow = null;
      return const Positioned(left: 0, top: 0, width: 0, height: 0, child: SizedBox.shrink());
    }
    final p = widget.palette, c = widget.cell;
    final at = s.listArrow = Rect.fromLTWH(c.right + 1, c.bottom - c.height.clamp(16, 28), 18, c.height.clamp(16, 28));
    return Positioned.fromRect(
      rect: at,
      child: Tooltip(
        message: 'Pick from the list (Alt+Down)',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: _open,
            child: DecoratedBox(
              decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(4), border: Border.all(color: p.accent)),
              child: Icon(Icons.arrow_drop_down_rounded, size: 16, color: p.text),
            ),
          ),
        ),
      ),
    );
  }
}
