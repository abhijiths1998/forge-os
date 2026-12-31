// The desktop's own look: every colour and type here is forge_ui's Still Water,
// following theme.json. What is added is only what forge_ui lacks. Every
// control takes the keyboard and shows where it is.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

class Look extends InheritedWidget {
  const Look({super.key, required this.palette, required super.child});

  final ForgePalette palette;

  static Look of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Look>()!;

  StillWater get _s => StillWater.of(palette);

  Color get ink => _s.ink;
  Color get dim => _s.dim;
  Color get accent => palette.accent;
  Color get onAccent => _s.onAccent;

  /// Tiles and fields, the one the pointer is on, and the chosen one.
  Color get fill => _s.fill;
  Color get hover => palette.hover;
  Color get selected => _s.selected;

  /// The ink, thinned: tracks, empty space, the steps still to come.
  Color wash(double opacity) => ink.withValues(alpha: opacity);

  /// The theme's window corners.
  double get radius => palette.cornerRadius.toDouble();

  TextStyle get body => _s.body.copyWith(fontFeatures: tabularFigures);
  TextStyle get strong => _s.strong.copyWith(fontFeatures: tabularFigures);
  TextStyle get small => _s.small.copyWith(fontFeatures: tabularFigures);

  @override
  bool updateShouldNotify(Look old) => !identical(old.palette, palette);
}

/// Anything that can be pressed: by pointer, Enter or Space, with a ring
/// round it while the keyboard is on it.
class Tap extends StatefulWidget {
  const Tap({super.key, required this.onTap, required this.builder, this.radius = 12, this.selected, this.checked, this.label, this.autofocus = false});

  final VoidCallback? onTap;
  final Widget Function(bool hover) builder;
  final double radius;
  final bool? selected, checked;
  final String? label;
  final bool autofocus;

  @override
  State<Tap> createState() => _TapState();
}

class _TapState extends State<Tap> {
  bool _hover = false, _focus = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    return Semantics(
      button: widget.checked == null,
      enabled: on,
      selected: widget.selected,
      checked: widget.checked,
      label: widget.label,
      child: FocusableActionDetector(
        enabled: on,
        autofocus: widget.autofocus,
        mouseCursor: on ? SystemMouseCursors.click : MouseCursor.defer,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        shortcuts: const {SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent()},
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap?.call())},
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius + 3),
              border: _focus ? Border.all(color: Look.of(context).accent, width: 2, strokeAlign: BorderSide.strokeAlignOutside) : null,
            ),
            child: widget.builder(_hover && on),
          ),
        ),
      ),
    );
  }
}

/// forge_ui's pill, with the keyboard's ring and autofocus round it.
class Btn extends StatelessWidget {
  const Btn(this.text, {super.key, required this.onTap, this.primary = false, this.autofocus = false, this.label, this.selected});

  final String text;
  final String? label;
  final VoidCallback? onTap;
  final bool primary, autofocus;
  final bool? selected;

  @override
  Widget build(BuildContext context) => Tap(
        onTap: onTap,
        label: label,
        radius: 20,
        autofocus: autofocus,
        selected: selected,
        // One stop for the keyboard: the ring's.
        builder: (_) => ExcludeFocus(child: PillButton(palette: Look.of(context).palette, label: text, filled: primary || (selected ?? false), onTap: onTap)),
      );
}

/// A tile to choose: a disk or what to do with it.
class Option extends StatelessWidget {
  const Option({super.key, required this.selected, required this.onTap, required this.child, this.autofocus = false});

  final bool selected, autofocus;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Tap(
      onTap: onTap,
      radius: l.radius,
      selected: selected,
      autofocus: autofocus,
      builder: (hover) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        decoration: BoxDecoration(
          color: selected ? l.selected : (hover ? l.hover : l.fill),
          borderRadius: BorderRadius.circular(l.radius),
          border: Border.all(color: selected ? l.accent : Colors.transparent, width: 2),
        ),
        child: child,
      ),
    );
  }
}

class Tick extends StatelessWidget {
  const Tick({super.key, required this.value, required this.onChanged, required this.child, this.top = false, this.panel = false, this.autofocus = false});

  /// [panel] draws the row as a panel of its own, all of which can be pressed.
  final bool value, top, panel, autofocus;
  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Tap(
      onTap: () => onChanged(!value),
      checked: value,
      radius: panel ? l.radius : 12,
      autofocus: autofocus,
      builder: (hover) => Container(
        padding: panel ? const EdgeInsets.symmetric(horizontal: 16, vertical: 9) : const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        decoration: panel ? BoxDecoration(color: hover ? l.hover : l.fill, borderRadius: BorderRadius.circular(l.radius)) : null,
        child: Row(crossAxisAlignment: top ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(color: value ? l.accent : l.wash(0.22), borderRadius: BorderRadius.circular(6)),
            child: value ? Icon(Icons.check, size: 17, color: l.onAccent) : null,
          ),
          const SizedBox(width: 12),
          Expanded(child: child),
        ]),
      ),
    );
  }
}

class Labelled extends StatelessWidget {
  const Labelled(this.label, this.child, {super.key});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          ExcludeSemantics(child: Text(label, style: Look.of(context).strong)),
          const SizedBox(height: 8),
          child,
        ]),
      );
}

/// A text field that keeps its own text; [value] wins when it changes from outside.
class Entry extends StatefulWidget {
  const Entry(this.label, {super.key, this.value = '', this.onChanged, this.secret = false, this.hint, this.autofocus = false});

  final String label, value;
  final ValueChanged<String>? onChanged;
  final bool secret, autofocus;
  final String? hint;

  @override
  State<Entry> createState() => _EntryState();
}

class _EntryState extends State<Entry> {
  late final _text = TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(Entry old) {
    super.didUpdateWidget(old);
    if (widget.onChanged != null && widget.value != _text.text) _text.text = widget.value;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Labelled(
      widget.label,
      TextField(
        controller: _text,
        autofocus: widget.autofocus,
        obscureText: widget.secret,
        enableSuggestions: !widget.secret,
        autocorrect: false,
        style: l.body,
        // Fill and focus ring are the theme's.
        decoration: InputDecoration(hintText: widget.hint),
        onChanged: widget.onChanged,
        textInputAction: TextInputAction.next,
      ),
    );
  }
}

class Select<T> extends StatelessWidget {
  const Select(this.label, {super.key, required this.value, required this.items, required this.onChanged, this.autofocus = false});

  final String label;
  final T value;
  final List<(T, String)> items;
  final ValueChanged<T> onChanged;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Labelled(
      label,
      DropdownButtonFormField<T>(
        key: ValueKey('$label $value ${items.length}'),
        initialValue: items.any((i) => i.$1 == value) ? value : null,
        autofocus: autofocus,
        isExpanded: true,
        menuMaxHeight: 360,
        borderRadius: BorderRadius.circular(14),
        focusColor: l.selected,
        style: l.body,
        icon: Icon(Icons.expand_more, size: 20, color: l.dim),

        items: [for (final (v, name) in items) DropdownMenuItem(value: v, child: Text(name, overflow: TextOverflow.ellipsis))],
        onChanged: (v) => v == null ? null : onChanged(v),
      ),
    );
  }
}

/// A long list to choose from: typing any part of a name narrows it down.
class SearchSelect extends StatefulWidget {
  const SearchSelect(this.label, {super.key, required this.value, required this.items, required this.onChanged, this.hint, this.after = '', this.autofocus = false});

  final String label, value, after;
  final String? hint;
  final List<(String, String)> items;
  final ValueChanged<String> onChanged;
  final bool autofocus;

  @override
  State<SearchSelect> createState() => _SearchSelectState();
}

class _SearchSelectState extends State<SearchSelect> {
  final _text = TextEditingController();
  final _focus = FocusNode();

  String _name(String value) => widget.items.where((i) => i.$1 == value).firstOrNull?.$2 ?? '';

  String get _chosen {
    final name = _name(widget.value);
    return name.isEmpty || widget.after.isEmpty ? name : '$name, ${widget.after}';
  }

  /// What is chosen, whatever was typed and left.
  void _rest() => _text.text = _chosen;

  /// The first letter typed replaces the name that stands there. After the
  /// frame, as a click puts the cursor in it first.
  void _all() => WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (mounted && _focus.hasFocus && _text.text == _chosen) _text.selection = TextSelection(baseOffset: 0, extentOffset: _text.text.length);
    })
    ..scheduleFrame();

  @override
  void initState() {
    super.initState();
    _rest();
    _focus.addListener(() {
      _focus.hasFocus ? _all() : _rest();
    });
    if (widget.autofocus) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _focus.requestFocus() : null);
  }

  @override
  void didUpdateWidget(SearchSelect old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value || old.after != widget.after || old.items.length != widget.items.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _rest();
        _all();
      });
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Labelled(
      widget.label,
      Listener(
        onPointerUp: (_) => _all(),
        child: DropdownMenu<String>(
        controller: _text,
        focusNode: _focus,
        requestFocusOnTap: true,
        enableFilter: true,
        hintText: widget.hint,
        expandedInsets: EdgeInsets.zero,
        menuHeight: 360,
        textStyle: l.body,
        // As high as the lists beside it, whatever its button would like.
        inputDecorationTheme: Theme.of(context).inputDecorationTheme.copyWith(constraints: BoxConstraints.tightFor(height: 48 + Theme.of(context).visualDensity.baseSizeAdjustment.dy)),
        trailingIcon: Icon(Icons.expand_more, size: 20, color: l.dim),
        selectedTrailingIcon: Icon(Icons.expand_less, size: 20, color: l.dim),
        filterCallback: (all, typed) {
          final t = typed.trim().toLowerCase();
          final starts = [for (final e in all) if (e.label.toLowerCase().startsWith(t)) e];
          return [...starts, for (final e in all) if (!starts.contains(e) && e.label.toLowerCase().contains(t)) e];
        },
        searchCallback: (all, typed) => all.isEmpty ? null : 0,
        dropdownMenuEntries: [for (final (value, name) in widget.items) DropdownMenuEntry(value: value, label: name)],
        onSelected: (v) {
          if (v != null) widget.onChanged(v);
          _focus.nextFocus();
        },
        ),
      ),
    );
  }
}

/// The drive of the design: a rounded case, a slot and a light.
class DriveIcon extends StatelessWidget {
  const DriveIcon({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(size: const Size(30, 30), painter: _Drive(color));
}

class _Drive extends CustomPainter {
  _Drive(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawRRect(RRect.fromLTRBR(3, 6, 21, 18, const Radius.circular(3)), p);
    canvas.drawLine(const Offset(7, 14.5), const Offset(11, 14.5), p);
    canvas.drawLine(const Offset(17, 14.5), const Offset(17.01, 14.5), p);
  }

  @override
  bool shouldRepaint(_Drive old) => old.color != color;
}
