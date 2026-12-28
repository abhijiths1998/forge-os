// The games from Arch's repositories: what installing one would bring, and the
// install itself, through the system's own password prompt (polkit).
import 'dart:io';

import 'games.dart';

bool gameInstalled(Game g) => File(g.exec).existsSync();

/// Every package an install would add, "name version (size)". Reads the local
/// package database only. Empty when it can't be told.
Future<List<String>> installPlan(String package) async {
  try {
    final r = await Process.run(
        'pacman', ['-Sp', '--needed', '--print-format', '%n %v %s', package],
        environment: {'LC_ALL': 'C'});
    if (r.exitCode != 0) return const [];
    return parsePlan(r.stdout as String);
  } on ProcessException {
    return const [];
  }
}

List<String> parsePlan(String out) => [
      for (final line in out.split('\n'))
        if (line.trim().split(' ') case [final name, final version, final size]
            when int.tryParse(size) != null)
          '$name $version (${(int.parse(size) / (1 << 20)).toStringAsFixed(1)} MB to download)',
    ];

/// Null when it worked, else what to tell the user.
Future<String?> installPackage(String package) async {
  try {
    final r = await Process.run('pkexec', ['pacman', '-S', '--needed', '--noconfirm', package]);
    if (r.exitCode == 0) return null;
    if (r.exitCode == 126 || r.exitCode == 127) return 'Not installed: the password was not given.';
    final lines = (r.stderr as String).trim().split('\n');
    return 'Not installed: ${lines.isEmpty ? 'pacman failed' : lines.last}';
  } on ProcessException {
    return 'Not installed: pkexec is not available.';
  }
}
