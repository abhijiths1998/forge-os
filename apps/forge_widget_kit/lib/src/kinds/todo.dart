// A to-do list: add, tick, drag to reorder, clear what's done.

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../content.dart';
import '../kit.dart';
import '../parts.dart';

final todoKind = WidgetKind(
  id: 'todo',
  name: 'To-do',
  description: 'A list you add to and tick off',
  icon: Icons.checklist_rounded,
  group: 'Productivity',
  small: const Size(240, 190),
  size: const Size(320, 300),
  large: const Size(380, 440),
  min: const Size(220, 150),
  options: const [
    WidgetOption.text('list', 'List name', '', help: 'Widgets with the same name show the same list. Empty: your main list.'),
  ],
  build: (context, spec, place) => _Todo(list: TodoList.of(spec.opt('list', '')), name: spec.opt('list', ''), place: place),
);

class _Todo extends StatefulWidget {
  const _Todo({required this.list, required this.name, required this.place});
  final TodoList list;
  final String name;
  final WidgetPlace place;

  @override
  State<_Todo> createState() => _TodoState();
}

class _TodoState extends State<_Todo> {
  final _new = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _new.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _add(String text) {
    widget.list.add(text);
    _new.clear();
    // The new task is at the end: show it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.list,
        builder: (context, _) => LayoutBuilder(builder: (context, c) {
          final s = still;
          final list = widget.list;
          final items = list.items;
          final title = widget.name.trim().isEmpty ? 'To-do' : widget.name.trim();
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            StillHeader(
              icon: Icons.checklist_rounded,
              title: title,
              trailing: items.isEmpty ? null : Text(list.left == 0 ? 'All done' : '${list.left} left', style: s.small.copyWith(fontFeatures: tabularFigures)),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: items.isEmpty
                  ? const EmptyState(icon: Icons.task_alt_rounded, title: 'Nothing to do', message: 'Type a task below and press Enter.')
                  // As tall as whole rows, so none is cut in half.
                  : LayoutBuilder(builder: (context, b) => Align(
                      alignment: Alignment.topCenter,
                      child: SizedBox(height: (b.maxHeight / _rowHeight).floor() * _rowHeight, child: ReorderableListView.builder(
                      scrollController: _scroll,
                      padding: EdgeInsets.zero,
                      buildDefaultDragHandles: false,
                      proxyDecorator: (child, _, _) => Material(color: s.selected, borderRadius: BorderRadius.circular(10), child: child),
                      itemCount: items.length,
                      onReorderItem: (from, to) {
                        final rest = [...items]..removeAt(from);
                        list.move(items[from].id, to < rest.length ? rest[to].id : null);
                      },
                      itemBuilder: (context, i) => _Row(key: ValueKey(items[i].id), list: list, item: items[i], index: i),
                    )))),
            ),
            // Only the tall one has room for it beside the field.
            if (list.done > 0 && c.maxHeight >= 250)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Align(alignment: Alignment.centerLeft, child: WidgetPill(label: 'Clear ${list.done} done', icon: Icons.clear_all_rounded, onTap: list.clearDone)),
              ),
            const SizedBox(height: 8),
            WidgetField(controller: _new, place: widget.place, hint: 'Add a task', onSubmitted: _add),
          ]);
        }),
      );
}

const _rowHeight = 32.0;

class _Row extends StatefulWidget {
  const _Row({super.key, required this.list, required this.item, required this.index});
  final TodoList list;
  final TodoItem item;
  final int index;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final s = still;
    final item = widget.item;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: SizedBox(
        height: _rowHeight,
        child: Row(children: [
          Semantics(
            checked: item.done,
            label: item.text,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.list.setDone(item.id, !item.done),
                child: SizedBox(
                  width: 28,
                  height: 32,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: item.done ? s.accent : Colors.transparent,
                        border: Border.all(color: item.done ? s.accent : s.dim, width: 1.5),
                      ),
                      child: item.done ? Icon(Icons.check_rounded, size: 13, color: s.onAccent) : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: ReorderableDragStartListener(
              index: widget.index,
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Container(
                  color: Colors.transparent,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    item.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: item.done ? s.body.copyWith(color: s.dim, decoration: TextDecoration.lineThrough, decorationColor: s.dim) : s.body,
                  ),
                ),
              ),
            ),
          ),
          if (_hover) RoundButton(icon: Icons.close_rounded, label: 'Delete ${item.text}', plain: true, size: 26, onTap: () => widget.list.remove(item.id)),
        ]),
      ),
    );
  }
}
