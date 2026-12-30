// The start menu's places and the person's name, read once as it opens.

import 'dart:io';

/// The XDG folder `key` ("DOCUMENTS"), else `fallback` under home.
String userDir(String key, String fallback) {
  final env = Platform.environment;
  final home = env['HOME'] ?? '';
  try {
    final config = env['XDG_CONFIG_HOME'] ?? '$home/.config';
    final line = RegExp('^XDG_${key}_DIR="(.*)"', multiLine: true).firstMatch(File('$config/user-dirs.dirs').readAsStringSync());
    if (line != null) return line[1]!.replaceFirst(r'$HOME', home);
  } catch (_) {
    // No such file: the usual names.
  }
  return '$home/$fallback';
}

/// The full name from /etc/passwd, else the login name.
String userName() {
  final login = Platform.environment['USER'] ?? '';
  try {
    for (final line in File('/etc/passwd').readAsLinesSync()) {
      final f = line.split(':');
      if (f.length > 4 && f[0] == login) {
        final full = f[4].split(',').first.trim();
        if (full.isNotEmpty) return full;
      }
    }
  } catch (_) {
    // Not readable: the login name.
  }
  return login.isEmpty ? 'You' : login[0].toUpperCase() + login.substring(1);
}
