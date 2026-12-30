// Rows that need a program the computer's tier left out stay away until it
// is installed.

import 'dart:io';

/// Whether [name] is a program on PATH. A variable so tests can say.
bool Function(String name) hasProgram = (name) =>
    (Platform.environment['PATH'] ?? '').split(':').any((dir) => dir.isNotEmpty && File('$dir/$name').existsSync());
