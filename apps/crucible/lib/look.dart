// The design's colours and controls (docs/design/setup-permissions/Main.dc.html),
// in dark and light. Every control takes the keyboard and shows where it is.
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

class Look extends InheritedWidget {
  const Look({super.key, required this.dark, required super.child});

  final bool dark;

  static Look of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Look>()!;

  static const peach = Color(0xFFF4B08F);
  static const onPeach = Color(0xFF2A1A22);

  Color get ink => dark ? const Color(0xFFF3F1F6) : const Color(0xFF1C1E33);
  Color get dim => dark ? const Color(0xFFD6D3E2) : const Color(0xFF454860);

  /// Peach where it is read as a line or letter: deeper on light glass.
  Color get accentInk => dark ? peach : const Color(0xFF9C4A26);
  Color get tile => dark ? const Color(0x17FFFFFF) : const Color(0x8CFFFFFF);
  Color get tileHover => dark ? const Color(0x24FFFFFF) : const Color(0xBFFFFFFF);
  Color get tileOn => dark ? const Color(0x30FFFFFF) : const Color(0xE6FFFFFF);
  Color get line => dark ? const Color(0x2EFFFFFF) : const Color(0x33202340);
  Color get field => dark ? const Color(0x660C1022) : const Color(0xB3FFFFFF);
  Color get free => dark ? const Color(0x26FFFFFF) : const Color(0x1F202340);

  TextStyle get body => weighted(500, size: 15, color: ink, height: 1.45).copyWith(fontFeatures: tabularFigures);
  TextStyle get strong => weighted(600, size: 15, color: ink, height: 1.45).copyWith(fontFeatures: tabularFigures);
  TextStyle get small => weighted(500, size: 13.5, color: dim, height: 1.45).copyWith(fontFeatures: tabularFigures);

  @override
  bool updateShouldNotify(Look old) => old.dark != dark;
}

/// The liquid glass panel.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.radius, required this.child, this.padding = EdgeInsets.zero});

  final double radius;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Look.of(context).dark;
    final shape = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: shape, boxShadow: const [BoxShadow(color: Color(0x660A0E22), blurRadius: 50, offset: Offset(0, 18), spreadRadius: -12)]),
      child: ClipRRect(
        borderRadius: shape,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: DecoratedBox(
            decoration: BoxDecoration(color: dark ? const Color(0xB8181C34) : const Color(0xE0F6F4FB)),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: shape,
                border: Border.all(color: dark ? const Color(0x3DFFFFFF) : const Color(0x99FFFFFF)),
                gradient: const LinearGradient(begin: Alignment(-0.3, -1), end: Alignment(0.3, 1), stops: [0, 0.38], colors: [Color(0x21FFFFFF), Color(0x05FFFFFF)]),
              ),
              child: Padding(padding: padding, child: Material(type: MaterialType.transparency, child: child)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Anything that can be pressed: by pointer, Enter or Space, with a ring
/// round it while the keyboard is on it.
class Tap extends StatefulWidget {
  const Tap({super.key, required this.onTap, required this.builder, this.radius = 15, this.selected, this.checked, this.label, this.autofocus = false});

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
              border: _focus ? Border.all(color: Look.of(context).accentInk, width: 2, strokeAlign: BorderSide.strokeAlignOutside) : null,
            ),
            child: widget.builder(_hover && on),
          ),
        ),
      ),
    );
  }
}

enum Kind { plain, primary, link }

class Btn extends StatelessWidget {
  const Btn(this.text, {super.key, required this.onTap, this.kind = Kind.plain, this.autofocus = false, this.label});

  final String text;
  final String? label;
  final VoidCallback? onTap;
  final Kind kind;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final off = onTap == null;
    return Tap(
      onTap: onTap,
      label: label,
      autofocus: autofocus,
      builder: (hover) {
        final fill = switch (kind) {
          Kind.primary when off => l.dark ? const Color(0x14FFFFFF) : const Color(0x14202340),
          Kind.primary => hover ? const Color(0xFFFFC4A7) : Look.peach,
          Kind.plain => hover ? l.tileOn : (l.dark ? const Color(0x1FFFFFFF) : const Color(0x99FFFFFF)),
          Kind.link => hover ? l.tileHover : Colors.transparent,
        };
        final ink = switch (kind) {
          Kind.primary when off => l.ink.withValues(alpha: 0.62),
          Kind.primary => Look.onPeach,
          Kind.link => l.dark ? const Color(0xFFFFC4A7) : l.accentInk,
          Kind.plain => l.ink,
        };
        return Container(
          height: kind == Kind.link ? 44 : 46,
          padding: EdgeInsets.symmetric(horizontal: kind == Kind.link ? 14 : 24),
          decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(15)),
          // As wide as its words, unless it is told to be wider.
          child: Center(widthFactor: 1, child: Text(text, style: l.strong.copyWith(color: ink))),
        );
      },
    );
  }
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
      radius: 18,
      selected: selected,
      autofocus: autofocus,
      builder: (hover) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        decoration: BoxDecoration(
          color: selected ? l.tileOn : (hover ? l.tileHover : l.tile),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: selected ? l.accentInk : Colors.transparent, width: 1.5),
        ),
        child: child,
      ),
    );
  }
}

class Tick extends StatelessWidget {
  const Tick({super.key, required this.value, required this.onChanged, required this.child, this.top = false, this.autofocus = false});

  final bool value, top, autofocus;
  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Tap(
      onTap: () => onChanged(!value),
      checked: value,
      autofocus: autofocus,
      radius: 14,
      builder: (hover) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(crossAxisAlignment: top ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: value ? Look.peach : l.field,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: value ? Look.peach : l.ink.withValues(alpha: 0.45), width: 1.5),
            ),
            child: value ? const Icon(Icons.check, size: 17, color: Look.onPeach) : null,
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

InputDecoration _field(Look l, {String? hint}) {
  OutlineInputBorder border(Color c, double w) => OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: c, width: w));
  return InputDecoration(
    hintText: hint,
    hintStyle: l.body.copyWith(color: l.dim.withValues(alpha: 0.8)),
    isDense: true,
    filled: true,
    fillColor: l.field,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    enabledBorder: border(l.line, 1.5),
    focusedBorder: border(l.accentInk, 2),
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
        cursorColor: l.accentInk,
        decoration: _field(l, hint: widget.hint),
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
        dropdownColor: l.dark ? const Color(0xFF232744) : const Color(0xFFF6F4FB),
        focusColor: l.tile,
        style: l.body,
        icon: Icon(Icons.expand_more, size: 20, color: l.dim),
        decoration: _field(l),
        items: [for (final (v, name) in items) DropdownMenuItem(value: v, child: Text(name, overflow: TextOverflow.ellipsis))],
        onChanged: (v) => v == null ? null : onChanged(v),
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
