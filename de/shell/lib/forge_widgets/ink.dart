// Which ink a bare widget (the big clock) takes: the wallpaper behind it
// says, as hearth-comp tells it (Event.backdrop).

import 'dart:math' as math;
import 'dart:ui';

import 'package:forge_bridge/forge_bridge.dart' show ScreenBackdrop;

/// Under this relative luminance light ink reads better than dark (the same
/// figure as hearth-comp's backdrop.rs, for the lock screen).
const lightInkBelow = 0.22;

/// Light ink (true) or dark (false) for text in [rect], a rect within the
/// desktop widgets' surface of size [area] (what the panels leave free).
/// Null if the picture isn't known.
bool? lightInkFor(List<ScreenBackdrop> screens, Size area, Rect rect) {
  if (screens.isEmpty || area.isEmpty) return null;
  // The screen whose free area is this surface; else the first.
  final s = screens.firstWhere((s) => (s.area.w - area.width).abs() < 2 && (s.area.h - area.height).abs() < 2, orElse: () => screens.first);
  if (s.width <= 0 || s.height <= 0 || s.luma.length != s.cols * s.rows) return null;
  int cell(double at, int screen, int cells) => at * cells ~/ screen;
  // The cells the rect touches.
  final x0 = math.max(0, cell(s.area.x + rect.left, s.width, s.cols));
  final y0 = math.max(0, cell(s.area.y + rect.top, s.height, s.rows));
  final x1 = math.min(s.cols, ((s.area.x + rect.right) * s.cols / s.width).ceil());
  final y1 = math.min(s.rows, ((s.area.y + rect.bottom) * s.rows / s.height).ceil());
  if (x1 <= x0 || y1 <= y0) return null;
  var sum = 0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      sum += s.luma[y * s.cols + x];
    }
  }
  return sum / ((x1 - x0) * (y1 - y0)) / 255 < lightInkBelow;
}

/// Where a bare widget's words are within its rect: the middle of it (the
/// clock is centred in a much wider box).
Rect inkRect(Rect widget) => Rect.fromLTWH(widget.left + widget.width * 0.2, widget.top, widget.width * 0.6, widget.height);
