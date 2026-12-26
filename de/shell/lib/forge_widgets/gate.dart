// Every Flutter frame costs the shell ~20 ms of CPU, so the desktop widgets
// only draw while they can be seen: a maximised or fullscreen window on the
// current workspace (a game, a video) or the lock screen pauses them. The
// widget view listens here, not to ShellState directly; while paused,
// changes are held back, and one catch-up rebuild runs when it's visible
// again. (The board, on the overlay, is only up while you look at it.)

import 'package:flutter/foundation.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import '../services/shell_state.dart';
import '../services/stats_history.dart';

class DesktopGate extends ChangeNotifier {
  DesktopGate._() {
    ShellState.instance.addListener(_onShell);
    WidgetsStore.instance.addListener(_onShell);
    StatsHistory.instance.tick.addListener(_onStats);
  }
  static final DesktopGate instance = DesktopGate._();

  bool _paused = false;
  bool _missedStats = false;

  /// Ticks with StatsHistory while the desktop shows.
  final stats = ValueNotifier<int>(0);

  bool get paused => _paused;

  bool _covered() {
    final s = ShellState.instance;
    if (WidgetsStore.instance.editing) return false;
    if (s.locked) return true;
    return s.toplevels.any((t) => t.workspace == s.activeWorkspace && !t.minimized && (t.maximized || t.fullscreen));
  }

  void _onShell() {
    final was = _paused;
    _paused = _covered();
    if (_paused) return;
    if (was) _catchUp();
    notifyListeners();
  }

  void _onStats() {
    if (_paused) {
      _missedStats = true;
      return;
    }
    stats.value++;
  }

  void _catchUp() {
    if (_missedStats) stats.value++;
    _missedStats = false;
  }

  /// Whether a widget in `place` should skip its own timers' repaints.
  static bool skip(bool onDesktop) => onDesktop && instance._paused;
}
