// Clocks and countdowns repaint on the minute (or second), and not at all
// while nobody can see them.

import 'dart:async';

import 'package:flutter/widgets.dart';

/// What clocks read; a test sets a time of its own.
DateTime Function() tickingClock = DateTime.now;

/// Wakes on every second or minute boundary, for clocks and countdowns.
mixin Ticking<T extends StatefulWidget> on State<T> {
  Timer? _timer;
  DateTime now = tickingClock();
  bool get everySecond;

  /// Skip repaints (a covered desktop); the next rebuild catches up.
  bool get paused => false;

  void startTicking() {
    now = tickingClock();
    _timer?.cancel();
    final n = DateTime.now();
    final wait = everySecond ? Duration(milliseconds: 1000 - n.millisecond) : Duration(seconds: 60 - n.second, milliseconds: -n.millisecond);
    _timer = Timer(wait, () {
      if (!mounted) return;
      if (!paused) setState(() => now = tickingClock());
      startTicking();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
