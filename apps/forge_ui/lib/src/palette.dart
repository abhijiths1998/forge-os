// Colours from a ForgeTheme: the Forge Glass base palette (light or dark,
// as in branding-source/glass/colors.py) tinted and accented by the theme.
// The Forge apps' own UI (ForgePalette) and forge-theme-sync's GTK/Qt
// colours come from the same values, so they always match.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'still_water.dart';
import 'theme.dart';

const fontFamily = 'Plus Jakarta Sans';

/// Forge Glass's colours before tinting (colors.py LIGHT / DARK).
class BasePalette {
  const BasePalette({
    required this.window,
    required this.windowFg,
    required this.inactiveFg,
    required this.view,
    required this.button,
    required this.header,
    required this.tooltip,
    required this.complementary,
    required this.complementaryFg,
    required this.negative,
    required this.neutral,
    required this.positive,
    required this.wmActive,
    required this.wmInactive,
    required this.accent,
    required this.focus,
    required this.hover,
    required this.link,
    required this.visited,
  });

  final (Color, Color) window;
  final Color windowFg;
  final Color inactiveFg;
  final (Color, Color) view;
  final (Color, Color) button;
  final (Color, Color) header;
  final Color tooltip;
  final (Color, Color) complementary;
  final Color complementaryFg;
  final Color negative;
  final Color neutral;
  final Color positive;
  final (Color, Color) wmActive; // background, foreground
  final (Color, Color) wmInactive;

  // Forge Glass's accent and the roles derived from it; a theme's own
  // accent gets the same offsets (ThemeColours.role).
  final Color accent;
  final Color focus;
  final Color hover;
  final Color link;
  final Color visited;

  static const dark = BasePalette(
    window: (Color(0xFF1A1C33), Color(0xFF20233D)),
    windowFg: Color(0xFFE4E6F4),
    inactiveFg: Color(0xFF9296B5),
    view: (Color(0xFF161830), Color(0xFF1E2139)),
    button: (Color(0xFF262A47), Color(0xFF2E3254)),
    header: (Color(0xFF1F2240), Color(0xFF1A1C33)),
    tooltip: Color(0xFF20233D),
    complementary: (Color(0xFF12142A), Color(0xFF1A1C33)),
    complementaryFg: Color(0xFFE4E6F4),
    negative: Color(0xFFF28B9B),
    neutral: Color(0xFFF6CFA8),
    positive: Color(0xFF8FD3A8),
    wmActive: (Color(0xFF1F2240), Color(0xFFE4E6F4)),
    wmInactive: (Color(0xFF1A1C33), Color(0xFF7C80A0)),
    accent: Color(0xFF7F8EF5),
    focus: Color(0xFF8A9BF7),
    hover: Color(0xFFA3B0FA),
    link: Color(0xFF9AAAFF),
    visited: Color(0xFFC3B7EE),
  );

  static const light = BasePalette(
    window: (Color(0xFFF3F2FA), Color(0xFFEAE8F6)),
    windowFg: Color(0xFF1E2140),
    inactiveFg: Color(0xFF6E7391),
    view: (Color(0xFFFBFBFE), Color(0xFFF3F2FA)),
    button: (Color(0xFFF7F6FC), Color(0xFFEAE8F6)),
    header: (Color(0xFFEDEBF8), Color(0xFFE4E1F4)),
    tooltip: Color(0xFFFBFBFE),
    complementary: (Color(0xFF232640), Color(0xFF2B2F4E)),
    complementaryFg: Color(0xFFE4E6F4),
    negative: Color(0xFFD9576E),
    neutral: Color(0xFFD98A3E),
    positive: Color(0xFF3E9E6C),
    wmActive: (Color(0xFFEDEBF8), Color(0xFF1E2140)),
    wmInactive: (Color(0xFFF3F2FA), Color(0xFF8A8EAA)),
    accent: Color(0xFF6C7CF0),
    focus: Color(0xFF6C7CF0),
    hover: Color(0xFF8A9BF7),
    link: Color(0xFF5A6BE0),
    visited: Color(0xFF9A6BD8),
  );
}

/// A theme's colours, resolved.
class ThemeColours {
  ThemeColours(this.theme) : base = theme.dark ? BasePalette.dark : BasePalette.light;

  final ForgeTheme theme;
  final BasePalette base;

  /// Rotate a Forge Glass colour's hue to the theme's tint and scale its
  /// colourfulness by the tint strength.
  Color tint(Color c) {
    if (theme.tintHue == ForgeTheme.referenceHue && theme.tintStrength == 1) return c;
    final hsl = HSLColor.fromColor(c);
    final hue = (hsl.hue + theme.tintHue - ForgeTheme.referenceHue) % 360;
    return hsl
        .withHue(hue < 0 ? hue + 360 : hue)
        .withSaturation((hsl.saturation * theme.tintStrength).clamp(0.0, 1.0))
        .toColor();
  }

  (Color, Color) tint2((Color, Color) p) => (tint(p.$1), tint(p.$2));

  Color get accent => theme.accent;

  /// A role colour (focus, hover...) for the theme's accent: Forge Glass's
  /// role, moved the way the accent moved from Forge Glass's accent (hue
  /// turned, saturation scaled, lightness shifted). Forge Glass's own accent
  /// gives its roles back exactly.
  Color role(Color baseRole) {
    final a = HSLColor.fromColor(accent);
    final b = HSLColor.fromColor(base.accent);
    final r = HSLColor.fromColor(baseRole);
    if (a.toColor() == b.toColor()) return baseRole;
    final sat = b.saturation == 0 ? r.saturation : r.saturation * a.saturation / b.saturation;
    return HSLColor.fromAHSL(
      1,
      (a.hue + r.hue - b.hue) % 360,
      sat.clamp(0.0, 1.0),
      (a.lightness + r.lightness - b.lightness).clamp(0.0, 1.0),
    ).toColor();
  }

  Color get focus => role(base.focus);
  Color get hover => role(base.hover);
  Color get link => role(base.link);
  Color get visited => role(base.visited);

  // Background alpha, from the window opacity: 41% gives
  // colors.py's window 105, header 95, titlebar 100, view 145, tooltip 170.
  int get windowAlpha => (theme.windowOpacity * 2.55).round().clamp(20, 255);
  int get headerAlpha => (windowAlpha - 10).clamp(20, 255);
  int get titlebarAlpha => (windowAlpha - 5).clamp(20, 255);
  int get viewAlpha => (windowAlpha + 40).clamp(20, 255);
  int get tooltipAlpha => (windowAlpha + 65).clamp(20, 255);
}

/// Colours for the Forge apps' own (Flutter) UI.
class ForgePalette {
  ForgePalette._(this.colours);

  factory ForgePalette.of(ForgeTheme theme) => ForgePalette._(ThemeColours(theme));

  /// The desktop's current theme: ~/.config/forge/theme.json, else stock
  /// Forge Glass (dark).
  static ForgePalette current() => ForgePalette.of(ForgeTheme.current() ?? forgeGlass);

  final ThemeColours colours;

  ForgeTheme get theme => colours.theme;
  bool get dark => theme.dark;

  /// Under ForgeDE the window's glass (its tint too) is hearth-comp's, so the
  /// app paints none of its own; elsewhere it brings the design's tint.
  static final bool onForgeGlass = Platform.environment['XDG_CURRENT_DESKTOP'] == 'Forge';

  // The Still Water table (de/docs/design/still-water): tint, ink and the two
  // white fills. No lines: things are set apart by space and fills.
  Color get _tint => dark ? const Color.fromRGBO(24, 28, 52, 1) : const Color.fromRGBO(244, 249, 246, 1);
  Color _white(double onDark, double onLight) => Colors.white.withValues(alpha: dark ? onDark : onLight);

  /// App window background.
  Color get window => onForgeGlass ? Colors.transparent : _tint.withValues(alpha: dark ? 0.72 : 0.80);

  /// Menus, dialogs and toasts: the app can't blur what is under them, so
  /// they are nearly solid.
  Color get surface => _tint.withValues(alpha: 0.95);

  /// A shade lighter than the window.
  Color get sidebar => _white(0.05, 0.20);
  Color get card => _white(0.10, 0.35);

  /// The selected row or tile.
  Color get selected => _white(0.18, 0.55);
  Color get hover => _white(0.08, 0.30);
  Color get text => dark ? const Color(0xFFF3F1F6) : const Color(0xFF14302F);
  Color get dimText => text.withValues(alpha: dark ? 0.72 : 0.77);
  Color get accent => colours.accent;
  /// White, or a dark ink on a light accent (the wallpaper's peach or sky).
  Color get onAccent => accent.computeLuminance() > 0.35 ? const Color(0xFF2A1A22) : Colors.white;

  /// Kept for code that draws a separator: nothing.
  Color get rim => Colors.transparent;
  Color get positive => colours.base.positive;
  Color get negative => colours.base.negative;
  int get cornerRadius => theme.cornerRadius;

  /// False when theme.json turns animations off.
  bool get motion => theme.extra['animations'] != 0;

  /// The same theme gives the same [ThemeData] object. It has to: its state
  /// closures never compare equal, so MaterialApp took every rebuild for a
  /// change of theme and animated between two identical ones.
  ThemeData materialTheme() {
    final key = jsonEncode(theme.toJson());
    var built = _built;
    if (built == null || built.$1 != key) _built = built = (key, _materialTheme());
    return built.$2;
  }

  static (String, ThemeData)? _built;

  ThemeData _materialTheme() {
    final brightness = dark ? Brightness.dark : Brightness.light;
    // Fields and menus: a fill, no line.
    OutlineInputBorder field([Color? edge]) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: edge == null ? BorderSide.none : BorderSide(color: edge, width: 1.5));
    final inputs = InputDecorationTheme(
      filled: true,
      isDense: true,
      fillColor: card,
      hoverColor: hover,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: field(),
      enabledBorder: field(),
      disabledBorder: field(),
      focusedBorder: field(accent),
      hintStyle: weighted(500, size: 13.5, color: dimText),
      labelStyle: weighted(500, size: 13.5, color: dimText),
    );
    final menu = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(surface),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
    );
    WidgetStateProperty<T> on<T>(T whenOn, T whenOff) =>
        WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? whenOn : whenOff);
    final button = ButtonStyle(
      textStyle: WidgetStatePropertyAll(weighted(650, size: 13)),
      animationDuration: const Duration(milliseconds: 120),
    );
    return ThemeData(
      fontFamily: fontFamily,
      brightness: brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: accent,
        brightness: brightness,
        primary: accent,
        onPrimary: onAccent,
        surface: Colors.transparent,
        // Tonal buttons: a fill like any other, not the seed's muddy one.
        secondaryContainer: selected,
        onSecondaryContainer: text,
      ),
      scaffoldBackgroundColor: Colors.transparent,
      // DropdownButton's menu takes this one.
      canvasColor: surface,
      hoverColor: hover,
      inputDecorationTheme: inputs,
      dropdownMenuTheme: DropdownMenuThemeData(inputDecorationTheme: inputs, menuStyle: menu),
      menuTheme: MenuThemeData(style: menu),
      switchTheme: SwitchThemeData(
        thumbColor: on(onAccent, Colors.white),
        trackColor: on(accent, dark ? selected : text.withValues(alpha: 0.22)),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      chipTheme: ChipThemeData(
        color: on(selected, card),
        surfaceTintColor: Colors.transparent,
        side: BorderSide.none,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        labelStyle: weighted(500, size: 12.5, color: text),
      ),
      listTileTheme: ListTileThemeData(
        titleTextStyle: weighted(500, size: 14, color: text, height: 1.35),
        subtitleTextStyle: weighted(500, size: 12.5, color: dimText, height: 1.35),
        leadingAndTrailingTextStyle: weighted(500, size: 12.5, color: dimText),
        iconColor: text,
      ),
      filledButtonTheme: FilledButtonThemeData(style: button),
      textButtonTheme: TextButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button.copyWith(
          side: const WidgetStatePropertyAll(BorderSide.none),
          backgroundColor: WidgetStatePropertyAll(card),
        ),
      ),
      dividerTheme: const DividerThemeData(color: Colors.transparent),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        elevation: 8,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: TextStyle(fontFamily: fontFamily, fontSize: 13, fontWeight: FontWeight.w500, color: text),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accent,
        selectionColor: accent.withValues(alpha: 0.35),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll(dimText.withValues(alpha: 0.4)),
        radius: const Radius.circular(8),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: text.withValues(alpha: 0.15),
        thumbColor: Colors.white,
        overlayColor: accent.withValues(alpha: 0.16),
        trackHeight: 4,
      ),
    );
  }
}

String? iniValue(String path, String group, String key) {
  final file = File(path);
  if (!file.existsSync()) return null;
  var inGroup = false;
  for (final line in file.readAsLinesSync()) {
    final t = line.trim();
    if (t.startsWith('[')) {
      inGroup = t == '[$group]';
    } else if (inGroup && t.startsWith('$key=')) {
      return t.substring(key.length + 1);
    }
  }
  return null;
}
