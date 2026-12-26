// The widget board (Super+D): a column of widgets sliding in from the
// left, over the windows, on the overlay surface. Its own list (board in
// widgets.json); "Customize" reorders, resizes, removes and adds; "Edit
// desktop" starts the desktop's edit mode.

import 'package:flutter/material.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import 'editor.dart';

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

  /// A widget's own "choose…" button.
  void _asked() {
    final w = _store.optionsRequest.value;
    if (w == null || !_store.board.contains(w)) return;
    _store.optionsRequest.value = null;
    setState(() => _options = w);
  }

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
        final board = GlassPanel(
          id: PaneId.board,
          palette: p,
          width: boardWidth,
          padding: EdgeInsets.zero,
          origin: Alignment.centerLeft,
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
                  icon: const LineIcon('layout-dashboard', size: 18),
                  onPressed: () {
                    s.closePopup();
                    _store.setEditing(true);
                  },
                ),
                IconButton(
                  tooltip: _customize ? 'Done' : 'Customize the board',
                  isSelected: _customize,
                  icon: LineIcon(_customize ? 'check' : 'sliders-horizontal', size: 18),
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
                  OutlinedButton.icon(onPressed: () => setState(() => _gallery = true), icon: const LineIcon('plus', size: 16), label: const Text('Add widget')),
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
              LineIcon('grip-horizontal', size: 16, color: p.dimText),
              const SizedBox(width: 6),
              Expanded(child: Text(kind?.name ?? w.kind, style: TextStyle(fontSize: 12, color: p.dimText))),
              _small('arrow-up', 'Move up', i > 0 ? () => _move(w, -1) : null),
              _small('arrow-down', 'Move down', i < _store.board.length - 1 ? () => _move(w, 1) : null),
              if ((kind?.options ?? const []).isNotEmpty) _small('sliders-horizontal', 'Options', () => setState(() => _options = w)),
              _small('trash-2', 'Remove', () => _store.remove(w)),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _small(String icon, String tip, VoidCallback? onTap) =>
      IconButton(onPressed: onTap, tooltip: tip, icon: LineIcon(icon, size: 16), visualDensity: VisualDensity.compact);
}
