// What the widgets you act on are made of: a header, an empty state with one
// next step, buttons, and a text field that takes the keyboard only while it
// is being used. All in Still Water's colours.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'data.dart';

StillWater get still => StillWater.of(WidgetData.instance.palette);

/// Icon and title, something quiet on the right.
class StillHeader extends StatelessWidget {
  const StillHeader({super.key, required this.icon, required this.title, this.trailing});
  final IconData icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final s = still;
    return SizedBox(
      height: 22,
      child: Row(children: [
        Icon(icon, size: 16, color: s.accent),
        const SizedBox(width: 8),
        Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 12.5, color: s.ink))),
        ?trailing,
      ]),
    );
  }
}

/// A card's secondary text is told apart by size and weight, not by a
/// weaker ink: on glass over a bright wallpaper a dimmed one can't be read.
extension CardText on StillWater {
  TextStyle get quiet => small.copyWith(color: ink);
}

/// Nothing to show yet: what this is, and the one thing to do about it.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String? message, action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final s = still;
    return LayoutBuilder(builder: (context, c) {
      final roomy = c.maxHeight >= 150, tall = c.maxHeight >= 104;
      return Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: c.maxWidth,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (tall) Icon(icon, size: roomy ? 28 : 20, color: s.accent),
              if (tall) SizedBox(height: roomy ? 10 : 6),
              Text(title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: s.strong),
              if (roomy && message != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(message!, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: s.quiet)),
              if (action != null) ...[SizedBox(height: roomy ? 12 : 8), WidgetPill(label: action!, primary: true, onTap: onAction)],
            ]),
          ),
        ),
      );
    });
  }
}

class _Pressable extends StatefulWidget {
  const _Pressable({required this.onTap, required this.builder, required this.label});
  final VoidCallback? onTap;
  final String label;
  final Widget Function(bool hover) builder;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _hover = false, _down = false;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: widget.label,
        child: MouseRegion(
          cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = _down = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onTapDown: (_) => setState(() => _down = true),
            onTapUp: (_) => setState(() => _down = false),
            onTapCancel: () => setState(() => _down = false),
            child: AnimatedScale(scale: _down ? 0.97 : 1, duration: const Duration(milliseconds: 120), child: widget.builder(_hover && widget.onTap != null)),
          ),
        ),
      );
}

/// A word (and maybe an icon) on the accent or on a fill.
class WidgetPill extends StatelessWidget {
  const WidgetPill({super.key, required this.label, this.icon, required this.onTap, this.primary = false});
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final s = still;
    final ink = primary ? s.onAccent : s.ink;
    return _Pressable(
      onTap: onTap,
      label: label,
      builder: (hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: primary ? Color.lerp(s.accent, s.onAccent, hover ? 0.08 : 0) : (hover ? s.selected : s.fill),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(icon, size: 16, color: ink)),
          Text(label, maxLines: 1, style: weighted(650, size: 12.5, color: ink)),
        ]),
      ),
    );
  }
}

/// A round icon button.
class RoundButton extends StatelessWidget {
  const RoundButton({super.key, required this.icon, required this.label, required this.onTap, this.primary = false, this.size = 30, this.plain = false});
  final IconData icon;

  /// Said by screen readers.
  final String label;
  final VoidCallback? onTap;
  final bool primary;

  /// No fill until the pointer is over it.
  final bool plain;
  final double size;

  @override
  Widget build(BuildContext context) {
    final s = still;
    return _Pressable(
      onTap: onTap,
      label: label,
      builder: (hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: primary ? Color.lerp(s.accent, s.onAccent, hover ? 0.08 : 0) : (hover ? s.selected : (plain ? Colors.transparent : s.fill)),
        ),
        child: Icon(icon, size: size * 0.56, color: primary ? s.onAccent : s.ink),
      ),
    );
  }
}

/// A line of text in a field.
const fieldLine = 20.0;

/// A text field on a widget. On the desktop the widgets' surface has no
/// keyboard until the pointer is on a field; Esc or a click elsewhere gives
/// it back.
class WidgetField extends StatefulWidget {
  const WidgetField({super.key, required this.controller, required this.place, required this.hint, this.label, this.onSubmitted, this.onChanged, this.onBlur, this.multiline = false});
  final TextEditingController controller;
  final WidgetPlace place;
  final String hint;
  final String? label;
  final ValueChanged<String>? onSubmitted, onChanged;
  final VoidCallback? onBlur;

  /// Fills the space, no box.
  final bool multiline;

  @override
  State<WidgetField> createState() => _WidgetFieldState();
}

class _WidgetFieldState extends State<WidgetField> {
  final _focus = FocusNode();
  late final Listenable _lost = WidgetData.instance.keyboardLost;
  bool _over = false;

  /// There is text below what shows.
  bool _more = false;

  /// Just after Esc: the keyboard is being handed back.
  Timer? _resting;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
    // The board is on the overlay, which keeps the keyboard itself.
    if (widget.place == WidgetPlace.desktop) _lost.addListener(_drop);
  }

  void _want() {
    if (widget.place == WidgetPlace.desktop) WidgetData.instance.wantKeyboard(this, (_over && _resting == null) || _focus.hasFocus);
  }

  void _onFocus() {
    _want();
    if (!_focus.hasFocus) widget.onBlur?.call();
    if (mounted) setState(() {});
  }

  /// The keyboard went elsewhere.
  void _drop() {
    // After Esc that is this field's own doing: the pointer may still be on it.
    if (_resting == null) _over = false;
    _focus.unfocus();
    _want();
  }

  /// Gives the keyboard back to the window. Ready again shortly, so that the
  /// next click on the field takes it even if the pointer never moved.
  void _escape() {
    _resting?.cancel();
    _resting = Timer(const Duration(milliseconds: 300), () {
      _resting = null;
      _want();
    });
    _focus.unfocus();
    _want();
  }

  @override
  void dispose() {
    _lost.removeListener(_drop);
    _focus.removeListener(_onFocus);
    _resting?.cancel();
    if (widget.place == WidgetPlace.desktop) WidgetData.instance.wantKeyboard(this, false);
    _focus.dispose();
    super.dispose();
  }

  bool _measure(ScrollMetrics m) {
    final more = m.extentAfter > 1;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  /// The last line fades out while there is more to scroll to.
  Widget _fading(Widget child) => NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _measure(n.metrics),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => _measure(n.metrics),
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.white, Colors.white, Colors.white.withValues(alpha: _more ? 0.15 : 1)],
              stops: [0, (1 - fieldLine * 1.5 / r.height).clamp(0.0, 1.0), 1],
            ).createShader(r),
            child: child,
          ),
        ),
      );

  void _point(bool over) {
    if (_over == over) return;
    _over = over;
    _want();
  }

  @override
  Widget build(BuildContext context) {
    final s = still;
    final field = TextField(
      controller: widget.controller,
      focusNode: _focus,
      expands: widget.multiline,
      maxLines: widget.multiline ? null : 1,
      textAlignVertical: widget.multiline ? TextAlignVertical.top : TextAlignVertical.center,
      cursorColor: s.accent,
      // Every line the same height, so whole ones can be shown.
      style: s.body.copyWith(height: fieldLine / s.body.fontSize!, leadingDistribution: TextLeadingDistribution.even),
      strutStyle: StrutStyle(fontFamily: s.body.fontFamily, fontSize: s.body.fontSize, height: fieldLine / s.body.fontSize!, leadingDistribution: TextLeadingDistribution.even, forceStrutHeight: true),
      // None of the app theme's box: the widget draws its own, or none.
      decoration: InputDecoration(
        isCollapsed: true,
        // The desktop's compact density would push the line off centre.
        visualDensity: VisualDensity.standard,
        filled: false,
        contentPadding: EdgeInsets.zero,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        hintText: widget.hint,
        hintMaxLines: widget.multiline ? 3 : 1,
        hintStyle: s.body.copyWith(height: fieldLine / s.body.fontSize!, leadingDistribution: TextLeadingDistribution.even, color: s.dim),
      ),
      onChanged: widget.onChanged,
      onTapOutside: (_) => _focus.unfocus(),
      // Enter keeps the field: the next task can be typed at once.
      onEditingComplete: () => widget.onSubmitted?.call(widget.controller.text),
    );
    return Semantics(
      label: widget.label ?? widget.hint,
      textField: true,
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _escape},
        child: MouseRegion(
          onEnter: (_) => _point(true),
          onHover: (_) => _point(true),
          onExit: (_) => _point(false),
          child: widget.multiline
              // As tall as whole lines, so none is cut in half.
              ? LayoutBuilder(
                  builder: (context, c) => Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(height: (c.maxHeight / fieldLine).floor() * fieldLine, child: ClipRect(child: _fading(field))),
                  ),
                )
              : AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  height: 34,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(color: _focus.hasFocus ? s.selected : s.fill, borderRadius: BorderRadius.circular(12)),
                  child: field,
                ),
        ),
      ),
    );
  }
}
