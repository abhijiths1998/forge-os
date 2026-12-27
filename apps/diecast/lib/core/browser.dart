// The browser the apps run in: an installed Chromium-family one, and what it
// calls its windows.
import 'dart:io';

class Browser {
  const Browser(this.name, this.path, this.appIdPrefix);
  final String name, path;

  /// First part of an --app window's Wayland app id.
  final String appIdPrefix;
}

/// In order of preference.
const _known = [
  ('Brave', ['brave', 'brave-browser'], 'brave'),
  ('Chromium', ['chromium', 'chromium-browser'], 'chrome'),
  ('Google Chrome', ['google-chrome-stable', 'google-chrome'], 'chrome'),
  ('Microsoft Edge', ['microsoft-edge-stable', 'microsoft-edge'], 'msedge'),
  ('Vivaldi', ['vivaldi-stable', 'vivaldi'], 'vivaldi'),
];

const noBrowser = 'No browser Diecast can use was found. Install Brave, Chromium, Google Chrome, Microsoft Edge or Vivaldi.';

Browser? findBrowser(Map<String, String> env) {
  final path = (env['PATH'] ?? '').split(':').where((d) => d.startsWith('/'));
  for (final (name, commands, prefix) in _known) {
    for (final command in commands) {
      for (final dir in path) {
        final file = File('$dir/$command');
        final stat = file.statSync();
        if (stat.type == FileSystemEntityType.file && stat.mode & 0x49 != 0) return Browser(name, file.path, prefix);
      }
    }
  }
  return null;
}

/// The profile folder inside an app's own data, or the browser's usual one.
/// It ends the window's app id, so apps of one site stay apart.
String profileDirectory(String id, {required bool shared}) => shared ? 'Default' : 'dc-$id';

/// The Wayland app id Chromium gives an --app window: the browser, the host
/// and path (not the port, query or fragment) with characters unfit for a
/// file name as "_", and the profile folder. Verified against Brave 158 by
/// test/e2e.sh.
String appId(Browser browser, Uri url, String profile) {
  var site = '${url.host.contains(':') ? '[${url.host}]' : url.host}_${url.path.isEmpty ? '/' : url.path}';
  site = site.replaceAll(RegExp(r'[\x00-\x20\x7f/\\:*?"<>|]'), '_');
  return '${browser.appIdPrefix}-$site-${profile.replaceAll(' ', '_')}';
}

/// Arguments for the browser; never goes through a shell.
List<String> browserArguments(Uri url, {required String id, required String? dataDir, required Map<String, String> env}) {
  final shared = dataDir == null;
  return [
    if (!shared) ...[
      '--user-data-dir=$dataDir',
      '--no-first-run',
      '--no-default-browser-check',
      // Forge's keyring is GNOME's; older Chromium builds don't look for it
      // on a desktop they don't know. Not for the shared profile: its
      // cookies must stay readable to the browser started the usual way.
      if (env['XDG_CURRENT_DESKTOP'] == 'Forge') '--password-store=gnome-libsecret',
    ],
    '--profile-directory=${profileDirectory(id, shared: shared)}',
    '--app=$url',
  ];
}
