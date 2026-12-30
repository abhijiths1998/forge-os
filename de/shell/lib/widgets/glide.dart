// The highlight that glides from one entry to the next (0.32 s; at once with
// reduced motion or animations off).

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'presence.dart';

const glideTime = Duration(milliseconds: 320);
const _glideCurve = Cubic(0.22, 1, 0.36, 1);

/// [glideTime] as this desktop animates.
Duration glideDuration(BuildContext context, ForgePalette p) =>
    MediaQuery.disableAnimationsOf(context) || !p.motion ? Duration.zero : glideTime * slowdown;

/// A child of a Stack, under its entries: [rect] is the chosen one's place,
/// null hides it where it is.
class Glide extends StatefulWidget {
  const Glide({super.key, required this.rect, required this.duration, required this.color, this.radius = 18});
  final Rect? rect;
  final Duration duration;
  final Color color;
  final double radius;

  @override
  State<Glide> createState() => _GlideState();
}

class _GlideState extends State<Glide> {
  Rect _at = Rect.zero;
  bool _shown = false, _jump = true;

  void _take() {
    final r = widget.rect;
    // Coming back from nowhere it appears, it doesn't fly in.
    _jump = !_shown;
    _shown = r != null;
    if (r != null) _at = r;
  }

  @override
  void initState() {
    super.initState();
    _take();
  }

  @override
  void didUpdateWidget(Glide old) {
    super.didUpdateWidget(old);
    if (old.rect != widget.rect) _take();
  }

  @override
  Widget build(BuildContext context) => AnimatedPositioned.fromRect(
        rect: _at,
        duration: _jump ? Duration.zero : widget.duration,
        curve: _glideCurve,
        child: IgnorePointer(
          child: AnimatedOpacity(
            opacity: _shown ? 1 : 0,
            duration: widget.duration == Duration.zero ? Duration.zero : const Duration(milliseconds: 200),
            child: DecoratedBox(decoration: BoxDecoration(color: widget.color, borderRadius: BorderRadius.circular(widget.radius))),
          ),
        ),
      );
}

/// One thing that can be chosen: the pointer over it moves the highlight,
/// a click runs it, a right click opens its menu.
class GlideEntry extends StatelessWidget {
  const GlideEntry({super.key, required this.label, required this.selected, required this.onPoint, required this.onTap, this.onMenu, required this.child});
  final String label;
  final bool selected;
  final VoidCallback onPoint, onTap;

  /// Where on the screen the right click was.
  final ValueChanged<Offset>? onMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        label: label,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => onPoint(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            onSecondaryTapUp: onMenu == null ? null : (d) => onMenu!(d.globalPosition),
            child: child,
          ),
        ),
      );
}
