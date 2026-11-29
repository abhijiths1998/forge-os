// The widget board (Super+D): a column of widgets sliding in from the
// left, over the windows, on the overlay surface. Its own list (board in
// widgets.json); "Customize" reorders, resizes, removes and adds; "Edit
// desktop" starts the desktop's edit mode.

import 'package:flutter/material.dart';

import '../services/shell_state.dart';
import 'editor.dart';
import 'kinds/clock.dart' show months;
import 'kit.dart';
import 'store.dart';

const boardWidth = 400.0;

class WidgetBoard extends StatefulWidget {
  const WidgetBoard({super.key});

  @override
  State<WidgetBoard> createState() => _WidgetBoardState();
}

class _WidgetBoardState extends State<WidgetBoard> {
  final _store = WidgetsStore.instance;
  bool _customize = false;
  bool _gallery = false;
  WidgetSpec? _options;

  void _add(WidgetKind k) {
    _store.board.add(WidgetSpec(id: WidgetsStore.newId(), kind: k.id, h: k.size.height));
    _store.changed();
    setState(() => _gallery = false);
  }

  void _move(WidgetSpec w, int by) {
    final i = _store.board.indexOf(w);
    final j = (i + by).clamp(0, _store.board.length - 1);
    if (i == j) return;
    _store.board
      ..removeAt(i)
      ..insert(j, w);
    _store.changed();
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final now = DateTime.now();
        const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
        final board = Container(
          width: boardWidth,
          decoration: BoxDecoration(
            color: p.window.withValues(alpha: 0.97),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: p.rim),
            boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 10))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 10, 8),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(days[now.weekday - 1], style: TextStyle(fontSize: 20, fontWeight: FontWeight.w300, color: p.text)),
                    Text('${now.day} ${months[now.month - 1]} ${now.year}', style: TextStyle(fontSize: 12, color: p.dimText)),
                  ]),
                ),
                IconButton(
                  tooltip: 'Edit desktop widgets',
                  icon: const Icon(Icons.dashboard_customize_rounded, size: 20),
                  onPressed: () {
                    s.closePopup();
                    _store.setEditing(true);
                  },
                ),
                IconButton(
                  tooltip: _customize ? 'Done' : 'Customize the board',
                  isSelected: _customize,
                  icon: Icon(_customize ? Icons.check_rounded : Icons.tune_rounded, size: 20),
                  onPressed: () => setState(() {
                    _customize = !_customize;
                    _gallery = false;
                    _options = null;
                  }),
                ),
              ]),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), children: [
                for (final w in _store.board) Padding(padding: const EdgeInsets.only(bottom: 10), child: _customize ? _editable(w) : _live(w)),
                if (_store.board.isEmpty && !_customize)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('No widgets on the board. Customize adds some.', textAlign: TextAlign.center, style: TextStyle(color: p.dimText)),
                  ),
                if (_customize)
                  OutlinedButton.icon(onPressed: () => setState(() => _gallery = true), icon: const Icon(Icons.add_rounded), label: const Text('Add widget')),
              ]),
            ),
          ]),
        );
        return Stack(clipBehavior: Clip.none, children: [
          board,
          if (_gallery) Positioned(left: boardWidth + 12, top: 0, child: Gallery(onPick: _add, onClose: () => setState(() => _gallery = false))),
          if (_options != null) Positioned(left: boardWidth + 12, top: 0, child: OptionsSheet(spec: _options!, onClose: () => setState(() => _options = null))),
        ]);
      },
    );
  }

  Widget _live(WidgetSpec w) => SizedBox(height: w.h, child: WidgetHost(spec: w, place: WidgetPlace.board, opaque: true));

  Widget _editable(WidgetSpec w) {
    final p = ShellState.instance.palette;
    final kind = widgetKinds[w.kind];
    final min = kind?.min.height ?? 80;
    final i = _store.board.indexOf(w);
    return Column(children: [
      SizedBox(height: w.h, child: WidgetHost(spec: w, place: WidgetPlace.board, opaque: true, interactive: false)),
      // Drag to resize; arrows, options and remove.
      GestureDetector(
        onVerticalDragUpdate: (d) {
          w.h = (w.h + d.delta.dy).clamp(min, 640);
          _store.changed();
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeRow,
          child: Container(
            height: 34,
            decoration: BoxDecoration(color: p.text.withValues(alpha: 0.05), borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12))),
            child: Row(children: [
              const SizedBox(width: 10),
              Icon(Icons.drag_handle_rounded, size: 16, color: p.dimText),
              const SizedBox(width: 6),
              Expanded(child: Text(kind?.name ?? w.kind, style: TextStyle(fontSize: 12, color: p.dimText))),
              _small(Icons.arrow_upward_rounded, 'Move up', i > 0 ? () => _move(w, -1) : null),
              _small(Icons.arrow_downward_rounded, 'Move down', i < _store.board.length - 1 ? () => _move(w, 1) : null),
              if ((kind?.options ?? const []).isNotEmpty) _small(Icons.tune_rounded, 'Options', () => setState(() => _options = w)),
              _small(Icons.delete_outline_rounded, 'Remove', () => _store.remove(w)),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _small(IconData icon, String tip, VoidCallback? onTap) =>
      IconButton(onPressed: onTap, tooltip: tip, icon: Icon(icon), iconSize: 16, visualDensity: VisualDensity.compact);
}
