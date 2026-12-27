// Copying, and then pasting into the window that was in front. The paste is
// a separate small program (linux/helper) run with a time limit: whatever
// happens to it, the copy is already made.
import 'dart:async';
import 'dart:io';

/// Puts [content] on the clipboard with wl-copy (which keeps serving it),
/// handing it over on stdin.
Future<bool> copy(List<int> content, String mime, {String exe = 'wl-copy'}) async {
  try {
    final p = await Process.start(exe, ['--type', mime]);
    // wl-copy leaves a child behind that holds these open.
    p.stdout.listen((_) {}, onError: (_) {});
    p.stderr.listen((_) {}, onError: (_) {});
    p.stdin.done.ignore();
    p.stdin.add(content);
    await p.stdin.close();
    return await p.exitCode.timeout(const Duration(seconds: 3), onTimeout: () {
          p.kill();
          return 1;
        }) ==
        0;
  } on IOException {
    return false;
  }
}

String get _helper => '${File(Platform.resolvedExecutable).parent.path}/tongs-paste';

Future<bool> _run(List<String> args, {String? exe}) async {
  try {
    final p = await Process.start(exe ?? _helper, args);
    p.stdout.listen((_) {});
    p.stderr.listen((_) {});
    final code = await p.exitCode.timeout(const Duration(milliseconds: 1500), onTimeout: () {
      p.kill(ProcessSignal.sigkill);
      return 1;
    });
    return code == 0;
  } on IOException {
    return false;
  }
}

/// Whether the compositor has the virtual keyboard protocol.
Future<bool> canPaste() => _run(['--probe']);

Future<bool> paste({required bool terminal}) => _run([if (terminal) '--shift']);

const _terminals = {
  'foot', 'footclient', 'kitty', 'alacritty', 'wezterm', 'org.wezfurlong.wezterm', 'ghostty',
  'com.mitchellh.ghostty', 'konsole', 'org.kde.konsole', 'gnome-terminal', 'gnome-terminal-server',
  'org.gnome.terminal', 'org.gnome.console', 'org.gnome.ptyxis', 'tilix', 'xfce4-terminal',
  'terminator', 'meniscus', 'org.forgeos.meniscus', //
};

/// Terminals paste with Ctrl+Shift+V.
bool isTerminal(String appId) => _terminals.contains(appId.toLowerCase());

final _window = RegExp(r'^\s*\[\d+\] ws\d+ (\S+) — .* (\S*)$');

/// The focused window's app id in `hearthctl state`'s output.
String focusedApp(String state) {
  for (final line in state.split('\n')) {
    final m = _window.firstMatch(line);
    if (m != null && m[2]!.split(',').contains('focused')) return m[1]!;
  }
  return '';
}

Future<String> queryFocusedApp() async {
  // hearthctl is forgectl's name from Forge OS 2.0 on.
  for (final ctl in ['hearthctl', 'forgectl']) {
    try {
      final r = await Process.run(ctl, ['state']).timeout(const Duration(milliseconds: 120));
      if (r.exitCode == 0) return focusedApp(r.stdout as String);
    } on ProcessException {
      continue;
    } on TimeoutException {
      return '';
    }
  }
  return '';
}
