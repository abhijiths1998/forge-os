// What a widget kind is: its name, sizes, options and how to build it.

import 'package:flutter/material.dart';

import 'data.dart';
import 'store.dart';

export 'card.dart';
export 'data.dart';
export 'drawings.dart';

/// Must match WIDGET_RADIUS in forge-comp's render.rs (the glass behind).
const widgetRadius = 22.0;

enum OptionType { toggle, choice, text, longText, number, date }

/// One setting of a widget kind, edited in the options sheet.
class WidgetOption {
  const WidgetOption.toggle(this.key, this.label, bool this.fallback, {this.help})
      : type = OptionType.toggle,
        choices = const {},
        min = 0,
        max = 0;
  const WidgetOption.choice(this.key, this.label, String this.fallback, this.choices, {this.help})
      : type = OptionType.choice,
        min = 0,
        max = 0;
  const WidgetOption.text(this.key, this.label, String this.fallback, {this.help, bool long = false})
      : type = long ? OptionType.longText : OptionType.text,
        choices = const {},
        min = 0,
        max = 0;
  /// A day, kept as "2027-03-25"; empty until picked.
  const WidgetOption.date(this.key, this.label, {this.help})
      : type = OptionType.date,
        fallback = '',
        choices = const {},
        min = 0,
        max = 0;
  const WidgetOption.number(this.key, this.label, num this.fallback, {required this.min, required this.max, this.help})
      : type = OptionType.number,
        choices = const {};

  final String key;
  final String label;
  final String? help;
  final OptionType type;
  final Object fallback;
  final Map<String, String> choices;
  final num min, max;
}

typedef WidgetBuilderFn = Widget Function(BuildContext context, WidgetSpec spec, WidgetPlace place);

class WidgetKind {
  const WidgetKind({
    required this.id,
    required this.name,
    required this.description,
    required this.icon,
    required this.group,
    required this.size,
    required this.min,
    required this.build,
    this.options = const [],
    this.onTap,
    this.bare = false,
    Size? small,
    Size? large,
  })  : _small = small,
        _large = large;

  final Size? _small, _large;

  /// The S, M and L of the gallery ([size] is M).
  Size get small => _small ?? min;
  Size get large => _large ?? size * 1.35;

  /// Drawn straight on the wallpaper: no card, no glass.
  final bool bare;

  final String id;
  final String name;
  final String description;
  final IconData icon;

  /// The gallery's section: Time, System, Media, Productivity…
  final String group;

  /// Default and smallest size on the desktop (logical px).
  final Size size;
  final Size min;
  final WidgetBuilderFn build;
  final List<WidgetOption> options;

  /// A tap on the card outside its own buttons (e.g. open Forge Thermal).
  final void Function(WidgetSpec spec)? onTap;
}

/// Every widget kind, by id. Filled by registerWidgets() (kinds/all.dart).
final widgetKinds = <String, WidgetKind>{};

/// The gallery's sections, in order.
const widgetGroups = ['Time', 'System', 'Media', 'Productivity', 'Gaming', 'Custom'];
