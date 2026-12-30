// Getting about without a mouse, as in Office: Alt or F10 goes to the ribbon's
// tabs, F6 round the parts of the window, Esc back to the document; a ring
// shows where the keyboard is.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

/// Whether rings are drawn: from the moment the keyboard is used to get about
/// until the pointer is.
final keyboardRings = ValueNotifier(false);

/// A ring round [child] while it, or something in it, has the keyboard.
class FocusRing extends StatefulWidget {
  const FocusRing({super.key, required this.palette, required this.child, this.radius = 9, this.node});

  final ForgePalette palette;
  final Widget child;
  final double radius;

  /// For a part of the window, to know whether the keyboard is in it.
  final FocusNode? node;

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool _has = false;

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: widget.node,
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (has) => setState(() => _has = has),
        child: ValueListenableBuilder(
          valueListenable: keyboardRings,
          child: widget.child,
          builder: (context, rings, child) => DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: _has && rings ? Border.all(color: widget.palette.colours.focus, width: 2) : null,
              borderRadius: BorderRadius.circular(widget.radius),
            ),
            child: child,
          ),
        ),
      );
}

/// Puts the keyboard on the first thing in [part], reading order. False if
/// there is nothing there to have it.
bool enter(FocusNode part) {
  if (part.context == null) return false;
  final inside = [for (final n in part.descendants) if (n.canRequestFocus && !n.skipTraversal && n.context != null) n];
  if (inside.isEmpty) return false;
  inside.sort((a, b) => (a.rect.top - b.rect.top).abs() > 12 ? a.rect.top.compareTo(b.rect.top) : a.rect.left.compareTo(b.rect.left));
  inside.first.requestFocus();
  return true;
}

/// The ribbon's tabs, drawn as forge_ui's Segmented but reached by keyboard:
/// arrows move along them, Enter opens one and goes on to its buttons.
class RibbonTabs extends StatelessWidget {
  const RibbonTabs({super.key, required this.palette, required this.tabs, required this.value, required this.nodes, required this.onChanged, required this.onEntered});

  final ForgePalette palette;
  final List<String> tabs;
  final String value;

  /// A node for each tab, kept by the window.
  final FocusNode Function(String tab) nodes;
  final ValueChanged<String> onChanged, onEntered;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: palette.hover, borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final t in tabs)
            FocusRing(
              palette: palette,
              child: FocusableActionDetector(
                focusNode: nodes(t),
                actions: {
                  ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
                    onEntered(t);
                    return null;
                  }),
                },
                child: Semantics(
                  button: true,
                  selected: t == value,
                  child: GestureDetector(
                    onTap: () => onChanged(t),
                    child: Pressable(
                      palette: palette,
                      child: AnimatedContainer(
                        duration: palette.motion ? Pressable.duration : Duration.zero,
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
                        decoration: BoxDecoration(color: t == value ? palette.selected : Colors.transparent, borderRadius: BorderRadius.circular(9)),
                        child: Text(t, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: palette.text)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      );
}
