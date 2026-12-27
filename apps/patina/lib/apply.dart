// Applying a ForgeTheme to the desktop. Everything follows
// ~/.config/forge/theme.json: forge-comp (ForgeDE) and Hyprland's look
// (forge-session's theme.lua), the shells, the Forge apps, Meniscus and
// Forge Code read it; forge-theme-sync takes it to GTK, Qt, the prompt,
// Flatpak and the login screen (forge-daemon or forged also run it when the
// file changes).
//   glass   - blur, edge and corners: cheap, so sliders apply them as they
//             move (forge-comp watches the file);
//   colours - everything else too: apps repaint, so this waits for a
//             slider's release.
// With "colour from wallpaper" on, the accent and tint in the file are the
// wallpaper engine's: they're kept, not overwritten with the app's copy.
import 'dart:convert';
import 'dart:io';

import 'package:forge_ui/forge_ui.dart';
import 'package:forge_ui/legacy.dart';

import 'engine.dart';
import 'motion.dart';

/// ~/.config/forge/patina.json: the app's own choices.
File get _prefs => File(appPath(ForgeTheme.currentFile.parent.path, 'patina.json', 'forge-themes.json'));

bool get keepWallpaper {
  try {
    return (jsonDecode(_prefs.readAsStringSync()) as Map)['keepWallpaper'] == true;
  } catch (_) {
    return false;
  }
}

set keepWallpaper(bool v) {
  _prefs.parent.createSync(recursive: true);
  _prefs.writeAsStringSync(jsonEncode({'keepWallpaper': v}));
}

/// The forge-theme-sync that came with ForgeDE (it has a version stamp): an old
/// copy elsewhere on PATH would push its own colours.
String get themeSync {
  for (final dir in ['/usr/bin', '/usr/local/bin']) {
    final file = File('$dir/forge-theme-sync');
    try {
      if (file.readAsStringSync().contains('\nVERSION = ')) return file.path;
    } catch (_) {
      // not there
    }
  }
  return 'forge-theme-sync';
}

class Applier {
  Future<void> _run(String cmd, List<String> args) async {
    try {
      await Process.run(cmd, args);
    } catch (_) {
      // not installed: the rest still applies
    }
  }

  /// `t` as it should be written: the wallpaper's colours (and the palette
  /// the engine wrote) kept when they lead, and always the desktop's motion.
  ForgeTheme _merged(ForgeTheme t) {
    t = keepMotion(t);
    final now = ForgeTheme.current();
    if (!t.accentFromWallpaper || now == null || !now.accentFromWallpaper) return t;
    return t.copyWith(
      accent: now.accent,
      tintHue: now.tintHue,
      dark: t.followWallpaperBrightness ? now.dark : t.dark,
      extra: {...t.extra, ...now.extra},
    );
  }

  void _write(ForgeTheme t) => _merged(t).writeTo(ForgeTheme.currentFile);

  Future<void> glass(ForgeTheme t) async {
    _write(t);
  }

  Future<void> colours(ForgeTheme t) async {
    _write(t);
    await _run(themeSync, []);
  }

  /// A whole theme: its look, and its wallpaper unless "keep my wallpaper".
  Future<void> all(ForgeTheme t) async {
    keepMotion(t).writeTo(ForgeTheme.currentFile);
    if (t.wallpaper != null && !keepWallpaper) await Engine.set(t.wallpaper!);
    await _run(themeSync, []);
  }
}
