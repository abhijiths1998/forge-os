// A surface is only rebuilt (and so only draws a frame) when something it
// shows has changed: the daemon's stats tick every two seconds, and most of
// what the shell holds is on no screen at any one time.

import 'package:flutter/foundation.dart';

/// Passes on `source`'s notifications only when `signature` changes.
class Selected extends ChangeNotifier {
  Selected(this.source, this.signature) : _last = signature() {
    source.addListener(_check);
  }

  final Listenable source;
  final Object? Function() signature;
  Object? _last;

  void _check() {
    final next = signature();
    if (next == _last) return;
    _last = next;
    notifyListeners();
  }

  @override
  void dispose() {
    source.removeListener(_check);
    super.dispose();
  }
}
