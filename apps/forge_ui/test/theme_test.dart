// The theme.json model: missing fields fall back to Forge Glass, and fields
// this version doesn't know survive a save (newer tools write them).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

void main() {
  test('a renamed-over theme.json counts as a change', () {
    expect(ForgeTheme.isThemeChange(FileSystemModifyEvent('/c/forge/theme.json', false, true)), isTrue);
    expect(ForgeTheme.isThemeChange(FileSystemMoveEvent('/c/forge/theme.tmp12', false, '/c/forge/theme.json')), isTrue);
    expect(ForgeTheme.isThemeChange(FileSystemModifyEvent('/c/forge/forge.toml', false, true)), isFalse);
  });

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
    expect(ForgeTheme.fromJson(json).followWallpaperBrightness, isFalse);
    final t = ForgeTheme.fromJson(json).copyWith(terminalOpacity: 80);
    final out = jsonDecode(jsonEncode(t.toJson())) as Map<String, dynamic>;
    expect(out['wallpaperPalette'], {'primary': '#123456'});
    expect(out['accentFromWallpaper'], true);
    expect(out['terminalPalette'], 'classic');
    expect(out['terminalOpacity'], 80);
    expect(out['accentFromWallpaper'], isTrue);
    // A known field is never shadowed by a stale copy in extra.
    expect(t.extra.containsKey('terminalOpacity'), isFalse);
  });

  test('built-in themes have unique ids and the Hydra family round-trips', () {
    final ids = builtInThemes.map((t) => t.id).toList();
    expect(ids.toSet().length, ids.length);
    final hydra = builtInThemes.where((t) => t.id.startsWith('hydra')).toList();
    expect(hydra.length, 6);
    expect(hydra.map((t) => hex(t.accent)).toSet().length, 6);
    for (final t in hydra) {
      final back = ForgeTheme.fromJson(jsonDecode(jsonEncode(t.toJson())) as Map<String, dynamic>);
      expect(back.toJson(), t.toJson(), reason: t.id);
      expect(back.cornerRadius, 12);
    }
  });
}
