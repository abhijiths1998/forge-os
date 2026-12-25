// What the desktop and the board share: a widget in its card, the gallery
// to add one, and the options sheet.

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import 'kit.dart';
import 'store.dart';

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
      body = Center(child: Text('Unknown widget "${spec.kind}"', style: TextStyle(color: ShellState.instance.palette.dimText)));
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


/// A floating sheet (gallery, options) in the shell's style.
class Sheet extends StatelessWidget {
  const Sheet({super.key, required this.paneId, required this.title, required this.child, required this.onClose, this.width = 560, this.maxHeight = 560, this.actions = const []});
  final int paneId;
  final String title;
  final Widget child;
  final VoidCallback onClose;
  final double width, maxHeight;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    final body = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 10, 6),
          child: Row(children: [
            Expanded(child: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text))),
            ...actions,
            IconButton(onPressed: onClose, icon: const LineIcon('x', size: 16), tooltip: 'Close'),
          ]),
        ),
        Flexible(child: child),
    ]);
    final sized = ConstrainedBox(constraints: BoxConstraints(maxHeight: maxHeight), child: body);
    // Over the board it is on the overlay, on a pane of its own. On the
    // desktop (edit mode) the widget surface has no panes: it keeps a fill.
    if (PaneScope.maybeOf(context) != null) {
      return GlassPanel(id: paneId, palette: p, width: width, padding: EdgeInsets.zero, origin: Alignment.centerLeft, child: sized);
    }
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: p.window.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.rim),
      ),
      child: Material(type: MaterialType.transparency, child: sized),
    );
  }
}

/// Every widget kind by section; a tap picks one.
class Gallery extends StatelessWidget {
  const Gallery({super.key, required this.onPick, required this.onClose});
  final ValueChanged<WidgetKind> onPick;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    final groups = <String, List<WidgetKind>>{};
    for (final k in widgetKinds.values) {
      groups.putIfAbsent(k.group, () => []).add(k);
    }
    final order = [...widgetGroups.where(groups.containsKey), ...groups.keys.where((g) => !widgetGroups.contains(g))];
    return Sheet(
      paneId: PaneId.gallery,
      title: 'Add a widget',
      onClose: onClose,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), shrinkWrap: true, children: [
        for (final g in order) ...[
          Padding(padding: const EdgeInsets.fromLTRB(4, 12, 0, 8), child: Text(g, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: StillWater.of(p).dim))),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final k in groups[g]!) _KindTile(kind: k, onTap: () => onPick(k)),
          ]),
        ],
      ]),
    );
  }
}

class _KindTile extends StatefulWidget {
  const _KindTile({required this.kind, required this.onTap});
  final WidgetKind kind;
  final VoidCallback onTap;

  @override
  State<_KindTile> createState() => _KindTileState();
}

class _KindTileState extends State<_KindTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 255,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _hover ? p.accent.withValues(alpha: 0.16) : p.text.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _hover ? p.accent.withValues(alpha: 0.6) : Colors.transparent),
          ),
          child: Row(children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: p.accent.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(10)),
              child: Icon(widget.kind.icon, size: 20, color: p.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.kind.name, style: TextStyle(fontWeight: FontWeight.w600, color: p.text)),
                Text(widget.kind.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: StillWater.of(p).dim)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A widget's settings, applied as they change.
class OptionsSheet extends StatelessWidget {
  const OptionsSheet({super.key, required this.spec, required this.onClose});
  final WidgetSpec spec;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final kind = widgetKinds[spec.kind];
    final p = ShellState.instance.palette;
    final store = WidgetsStore.instance;
    void set(String key, Object? v) {
      spec.options[key] = v;
      store.changed();
    }

    return Sheet(
      paneId: PaneId.options,
      title: '${kind?.name ?? spec.kind} options',
      width: 440,
      onClose: onClose,
      child: ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 18), shrinkWrap: true, children: [
        if (kind == null || kind.options.isEmpty) Text('Nothing to set for this one.', style: TextStyle(color: StillWater.of(p).dim)),
        for (final o in kind?.options ?? const <WidgetOption>[])
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: switch (o.type) {
              OptionType.toggle => _Labeled(o, Switch(value: spec.opt(o.key, o.fallback as bool), onChanged: (v) => set(o.key, v))),
              // Chips, not a drop-down: its menu would fall outside the pane.
              OptionType.choice => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(o.label, style: TextStyle(color: p.text)),
                  if (o.help != null) Text(o.help!, style: TextStyle(fontSize: 11, color: StillWater.of(p).dim)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final e in o.choices.entries)
                      ChoiceChip(
                        label: Text(e.value),
                        selected: e.key == (o.choices.containsKey(spec.opt(o.key, o.fallback as String)) ? spec.opt(o.key, o.fallback as String) : o.fallback as String),
                        onSelected: (_) => set(o.key, e.key),
                      ),
                  ]),
                ]),
              OptionType.number => _Labeled(
                  o,
                  SizedBox(
                    width: 200,
                    child: Slider(
                      value: spec.opt<double>(o.key, (o.fallback as num).toDouble()).clamp(o.min.toDouble(), o.max.toDouble()),
                      min: o.min.toDouble(),
                      max: o.max.toDouble(),
                      divisions: (o.max - o.min).round().clamp(1, 200),
                      label: '${spec.opt<double>(o.key, (o.fallback as num).toDouble()).round()}',
                      onChanged: (v) => set(o.key, v.round()),
                    ),
                  ),
                ),
              OptionType.text || OptionType.longText => _TextOption(o: o, initial: spec.opt(o.key, o.fallback as String), onChanged: (v) => set(o.key, v)),
            },
          ),
      ]),
    );
  }
}

class _Labeled extends StatelessWidget {
  const _Labeled(this.o, this.control);
  final WidgetOption o;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(o.label, style: TextStyle(color: p.text)),
          if (o.help != null) Text(o.help!, style: TextStyle(fontSize: 11, color: StillWater.of(p).dim)),
        ]),
      ),
      control,
    ]);
  }
}

class _TextOption extends StatefulWidget {
  const _TextOption({required this.o, required this.initial, required this.onChanged});
  final WidgetOption o;
  final String initial;
  final ValueChanged<String> onChanged;

  @override
  State<_TextOption> createState() => _TextOptionState();
}

class _TextOptionState extends State<_TextOption> {
  late final _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    final long = widget.o.type == OptionType.longText;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(widget.o.label, style: TextStyle(color: p.text)),
      if (widget.o.help != null) Text(widget.o.help!, style: TextStyle(fontSize: 11, color: StillWater.of(p).dim)),
      const SizedBox(height: 6),
      TextField(
        controller: _c,
        minLines: long ? 3 : 1,
        maxLines: long ? 8 : 1,
        style: TextStyle(color: p.text, fontSize: 13, fontFamily: long ? 'monospace' : null),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: p.text.withValues(alpha: 0.06),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
        ),
        onChanged: widget.onChanged,
      ),
    ]);
  }
}
