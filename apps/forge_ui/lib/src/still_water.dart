// The Still Water design's colour and type table
// (de/docs/design/still-water/PROMPT.md, s.css): what sits on hearth-comp's
// glass. The accent is the theme's; everything else follows light or dark.

import 'package:flutter/material.dart';

import 'palette.dart';

/// Text on `accent` that keeps 4.5:1: the design's dark ink or white, and
/// black for the mid-tones neither of them reaches.
Color textOn(Color accent) {
  double contrast(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    return (x > y ? x + 0.05 : y + 0.05) / (x > y ? y + 0.05 : x + 0.05);
  }

  const inks = [Color(0xFF2A1A22), Colors.white];
  final best = contrast(accent, inks[0]) >= contrast(accent, inks[1]) ? inks[0] : inks[1];
  return contrast(accent, best) >= 4.5 ? best : Colors.black;
}

/// A weight of the variable Plus Jakarta Sans (and of any static fallback).
TextStyle weighted(double weight, {double? size, Color? color, double? height, double letterSpacing = 0}) => TextStyle(
      fontFamily: fontFamily,
      fontVariations: [FontVariation('wght', weight)],
      fontWeight: FontWeight.values[(weight / 100).round().clamp(1, 9) - 1],
      fontSize: size,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );

/// Digits of one width, for columns of numbers (the clocks keep the
/// design's proportional ones).
const tabularFigures = [FontFeature.tabularFigures()];

class StillWater {
  const StillWater({required this.dark, required this.accent});

  factory StillWater.of(ForgePalette p) => StillWater(dark: p.dark, accent: p.accent);

  final bool dark;
  final Color accent;

  Color get ink => dark ? const Color(0xFFF3F1F6) : const Color(0xFF14302F);

  /// Secondary text.
  Color get dim => ink.withValues(alpha: dark ? 0.72 : 0.77);
  Color get onAccent => textOn(accent);

  /// A tile or field on glass.
  Color get fill => Colors.white.withValues(alpha: dark ? 0.10 : 0.35);

  /// The selected one (--fill2).
  Color get selected => Colors.white.withValues(alpha: dark ? 0.18 : 0.55);

  /// 14 px medium: the desktop's ordinary text.
  TextStyle get body => weighted(500, size: 14, color: ink, height: 1.35);

  /// The same, emphasised (650).
  TextStyle get strong => weighted(650, size: 14, color: ink, height: 1.35);

  /// 12.5 px secondary.
  TextStyle get small => weighted(500, size: 12.5, color: dim, height: 1.35);
}
