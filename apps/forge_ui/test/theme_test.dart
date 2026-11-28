// The theme.json model: missing fields fall back to Forge Glass, and fields
// this version doesn't know survive a save (newer tools write them).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

void main() {
  test('terminalPalette defaults to the accent and reads classic', () {
    expect(ForgeTheme.fromJson({}).terminalPalette, 'accent');
    expect(ForgeTheme.fromJson({'terminalPalette': 'classic'}).terminalPalette, 'classic');
    expect(ForgeTheme.fromJson({'terminalPalette': 42}).terminalPalette, 'accent');
  });

  test('unknown fields survive a round trip and an edit', () {
    final json = {
      'accent': '#E5484D',
      'terminalPalette': 'classic',
      'wallpaperPalette': {'primary': '#123456'},
      'accentFromWallpaper': true,
    };
    final t = ForgeTheme.fromJson(json).copyWith(terminalOpacity: 80);
    final out = jsonDecode(jsonEncode(t.toJson())) as Map<String, dynamic>;
    expect(out['wallpaperPalette'], {'primary': '#123456'});
    expect(out['accentFromWallpaper'], true);
    expect(out['terminalPalette'], 'classic');
    expect(out['terminalOpacity'], 80);
    // A known field is never shadowed by a stale copy in extra.
    expect(t.extra.containsKey('terminalOpacity'), isFalse);
  });
}
