// Panels stay a moment after they're dismissed, so hearth-comp can fade them
// out with their content still painted, and can turn back if they're asked
// for again.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../services/panes.dart';

/// A little longer than the compositor's close.
const linger = Duration(milliseconds: 220);

/// How much slower than usual the compositor animates: content stays that
/// much longer, or it vanishes out of its glass. 0 with animations off.
double slowdown = 1;

/// [slowdown] from theme.json's `animations` speed (null if unsaid) and
/// forge.toml's switch and duration factor, combined as hearth-comp does.
double slowdownFor(Object? theme, bool enabled, double factor) {
  var speed = theme is bool ? (theme ? 1.0 : 0.0) : (theme is num ? theme.toDouble().clamp(0.0, 4.0) : 1.0);
  if (!enabled || speed <= 0) return 0;
  if (factor > 0) speed = (speed / factor).clamp(0.1, 4.0);
  return speed >= 1 ? 1 : 1 / speed;
}

class PresenceItem {
  const PresenceItem(this.key, this.child, {this.zone});
  final Object key;
  final Widget child;

  /// Panels of one zone sit in the same place: a new one hides what is left
  /// of the others (their glass still fades).
  final String? zone;

  /// The zone of a panel over the whole screen, which shares it with all.
  static const full = 'full';
}

class _Kept {
  _Kept(this.item);
  PresenceItem item;
  bool open = true, content = true;
  Timer? leaving;
}

class Presence extends StatefulWidget {
  const Presence({super.key, required this.items, required this.builder, this.hidden = false});
  final List<PresenceItem> items;

  /// Lays the kept panels out; each is already in its PaneScope.
  final Widget Function(List<Widget> children) builder;

  /// What is leaving shows no content (something else is in its place).
  final bool hidden;

  @override
  State<Presence> createState() => _PresenceState();
}

class _PresenceState extends State<Presence> {
  final _kept = <_Kept>[];

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(Presence old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final now = {for (final i in widget.items) i.key: i};
    final entering = [for (final i in widget.items) if (!_kept.any((k) => k.item.key == i.key)) i];
    for (final k in _kept) {
      final item = now[k.item.key];
      if (item != null) {
        k.item = item;
        k.leaving?.cancel();
        k.leaving = null;
        k.open = k.content = true;
      } else if (k.open) {
        k.open = false;
        k.leaving = Timer(linger * slowdown, () {
          if (mounted) setState(() => _kept.remove(k));
        });
      }
      if (!k.open && (widget.hidden || entering.any((e) => e.zone != null && (e.zone == k.item.zone || e.zone == PresenceItem.full || k.item.zone == PresenceItem.full)))) {
        k.content = false;
      }
    }
    // In the list's order where it says, what's leaving where it was.
    for (final (i, item) in widget.items.indexed) {
      if (!_kept.any((k) => k.item.key == item.key)) _kept.insert(i.clamp(0, _kept.length), _Kept(item));
    }
  }

  @override
  void dispose() {
    for (final k in _kept) {
      k.leaving?.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder([
        for (final k in _kept)
          KeyedPresence(key: ValueKey(k.item.key), open: k.open, content: k.content, child: k.item.child),
      ]);
}

/// One kept panel. A leaving one takes no clicks. (A widget of its own so a
/// Stack can position it: [PresenceFill].)
class KeyedPresence extends StatelessWidget {
  const KeyedPresence({super.key, required this.open, required this.content, required this.child});
  final bool open, content;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(ignoring: !open, child: PaneScope(open: open, content: content, child: child));
}
