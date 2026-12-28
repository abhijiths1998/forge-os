// The look is the desktop's, never the app's own.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:forge_ui/forge_ui.dart';
import 'package:stockpile/main.dart';
import 'package:stockpile/ui.dart';

import 'fake.dart';

/// The apps read ~/.config/forge/theme.json: hand them a throw-away one.
base class _Theme extends IOOverrides {
  _Theme(this.path);
  final String path;

  @override
  File createFile(String p) => super.createFile(p.endsWith('/forge/theme.json') ? path : p);
}

/// theme.json as ForgeDE writes it, with [change] over the defaults.
File useTheme(Map<String, Object?> change) {
  final dir = Directory.systemTemp.createTempSync('stockpile_theme_');
  final file = File('${dir.path}/theme.json')..writeAsStringSync(jsonEncode({...forgeGlass.toJson(), ...change}));
  final before = IOOverrides.current;
  IOOverrides.global = _Theme(file.path);
  addTearDown(() {
    IOOverrides.global = before;
    dir.deleteSync(recursive: true);
  });
  return file;
}

void main() {
  test('no colour is written in lib', () {
    final literal = RegExp(r'\bColor(\.from\w+)?\(|0x[0-9A-Fa-f]{8}|\bColors\.(?!transparent\b)\w+|HS[LV]Color');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        for (final (i, line) in f.readAsLinesSync().indexed)
          if (literal.hasMatch(line)) '${f.path}:${i + 1}: ${line.trim()}',
    ];
    expect(found, isEmpty);
  });

  testWidgets('accent, light or dark, corners and animations follow theme.json, live', (t) async {
    await t.binding.setSurfaceSize(const Size(1100, 780));
    final file = useTheme({'dark': true, 'accent': '#f4b08f', 'cornerRadius': 6});
    await t.pumpWidget(StockpileApp(backend: world()));
    await t.pumpAndSettle();
    Look look() => Style.of(t.element(find.text('Look through')));
    expect(look().p.dark, true);
    expect(look().p.accent, const Color(0xFFF4B08F));
    expect(look().radius, 6);
    expect(look().moves, true);

    file.writeAsStringSync(
      jsonEncode({...forgeGlass.toJson(), 'dark': false, 'accent': '#1f6d6b', 'cornerRadius': 20, 'animations': 0}),
    );
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(look().p.dark, false);
    expect(look().p.accent, const Color(0xFF1F6D6B));
    expect(look().radius, 20);
    expect(look().moves, false);
    expect(MediaQuery.disableAnimationsOf(t.element(find.text('Look through'))), true);
    await t.pumpWidget(const SizedBox());
  });
}
