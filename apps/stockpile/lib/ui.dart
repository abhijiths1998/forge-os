// The pieces the screens are made of. Still Water: no lines and no outlines,
// only space and fills, and every colour comes from the desktop's theme.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

/// The palette and type of the moment, handed down to every screen.
class Look {
  Look(this.p) : s = StillWater.of(p);

  final ForgePalette p;
  final StillWater s;

  /// The corner radius of tiles, following the desktop's.
  double get radius => p.cornerRadius.clamp(0, 22).toDouble();
  BorderRadius get corners => BorderRadius.circular(radius);

  bool get moves => p.motion && p.theme.extra['animations'] != false;
}

class Style extends InheritedWidget {
  const Style({super.key, required this.look, required super.child});

  final Look look;

  static Look of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Style>()!.look;

  @override
  bool updateShouldNotify(Style old) => true;
}

/// A tile on the glass; the selected one has the lighter fill and a dot.
class Tile extends StatelessWidget {
  const Tile({super.key, required this.child, this.selected = false, this.onTap, this.padding, this.dot = false, this.label});

  final Widget child;
  final bool selected, dot;
  final VoidCallback? onTap;
  final EdgeInsets? padding;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    final inner = Stack(
      children: [
        Padding(padding: padding ?? const EdgeInsets.symmetric(horizontal: 18, vertical: 12), child: child),
        if (dot && selected)
          Positioned(
            left: 6,
            top: 0,
            bottom: 0,
            child: Center(
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: l.p.accent, shape: BoxShape.circle),
              ),
            ),
          ),
      ],
    );
    return Semantics(
      selected: onTap == null ? null : selected,
      label: label,
      child: Material(
        color: selected ? l.s.selected : l.s.fill,
        borderRadius: l.corners,
        clipBehavior: Clip.antiAlias,
        child: onTap == null
            ? inner
            : InkWell(
                onTap: onTap,
                hoverColor: l.p.hover,
                focusColor: l.s.selected,
                hoverDuration: Pressable.duration,
                child: inner,
              ),
      ),
    );
  }
}

/// Name over a secondary line.
class Two extends StatelessWidget {
  const Two(this.title, this.note, {super.key});

  final String title, note;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: l.s.strong),
        if (note.isNotEmpty) Text(note, style: l.s.small),
      ],
    );
  }
}

class Heading extends StatelessWidget {
  const Heading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10, left: 2),
    child: Semantics(header: true, child: Text(text, style: Style.of(context).s.strong)),
  );
}

/// A secondary line of its own.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.top = 12});

  final String text;
  final double top;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(10, top, 10, 0),
    child: Text(text, style: Style.of(context).s.small),
  );
}

class Button extends StatelessWidget {
  const Button(this.label, this.onTap, {super.key, this.main = false});

  final String label;
  final VoidCallback? onTap;

  /// The one the screen suggests.
  final bool main;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: PillButton(palette: l.p, label: label, onTap: onTap, filled: main),
    );
  }
}

/// A quiet word in the accent that does something.
class Link extends StatelessWidget {
  const Link(this.label, this.onTap, {super.key});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    // On a light theme a pale accent cannot be read, so the ink is used.
    final colour = l.p.accent.computeLuminance() > 0.35 && !l.p.dark ? l.s.ink : l.p.accent;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(foregroundColor: colour, padding: const EdgeInsets.symmetric(horizontal: 8)),
      child: Text(label, style: weighted(650, size: 13, color: colour)),
    );
  }
}

class Tick extends StatelessWidget {
  const Tick(this.value, this.onChanged, {super.key, required this.label});

  final bool value;
  final VoidCallback? onChanged;
  final String label;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return Semantics(
      label: label,
      child: Checkbox(
        value: value,
        onChanged: onChanged == null ? null : (_) => onChanged!(),
        activeColor: l.p.accent,
        checkColor: l.p.onAccent,
        focusColor: l.s.selected,
        side: BorderSide(color: l.s.dim, width: 1.6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
    );
  }
}

/// One choice from a few, on a fill.
class Choice<T> extends StatelessWidget {
  const Choice({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.width = 230,
    required this.label,
  });

  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  final double width;
  final String label;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return Semantics(
      label: label,
      child: Container(
        width: width,
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(color: l.s.fill, borderRadius: BorderRadius.circular(12)),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            focusColor: l.s.selected,
            dropdownColor: l.p.surface,
            borderRadius: BorderRadius.circular(12),
            style: l.s.body,
            iconEnabledColor: l.s.dim,
            items: [
              for (final e in options.entries)
                DropdownMenuItem(
                  value: e.key,
                  child: Text(e.value, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ),
      ),
    );
  }
}

/// A thin bar showing a share of a whole; without [value] it runs.
class Bar extends StatelessWidget {
  const Bar(this.value, {super.key, this.height = 10, required this.label});

  final double? value;
  final double height;
  final String label;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    final v = value ?? (l.moves ? null : 0.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: LinearProgressIndicator(
        value: v?.clamp(0.0, 1.0),
        minHeight: height,
        color: l.p.accent,
        backgroundColor: l.s.selected,
        semanticsLabel: label,
      ),
    );
  }
}
