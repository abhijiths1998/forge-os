// The window's line to `anvil`: one command, one JSON answer.
import 'dart:convert';
import 'dart:io';

class AnvilError implements Exception {
  AnvilError(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class Core {
  Future<dynamic> run(List<String> args);
}

class ProcessCore implements Core {
  /// Beside the window, unless told otherwise.
  static String get program {
    final env = Platform.environment['ANVIL_CORE'];
    if (env != null && env.isNotEmpty) return env;
    final beside = '${File(Platform.resolvedExecutable).parent.path}/anvil';
    return File(beside).existsSync() ? beside : 'anvil';
  }

  @override
  Future<dynamic> run(List<String> args) async {
    final ProcessResult r;
    try {
      r = await Process.run(program, [...args, '--json'], stdoutEncoding: utf8, stderrEncoding: utf8);
    } on ProcessException {
      throw AnvilError('Anvil\'s engine could not be started ($program).');
    }
    dynamic answer;
    try {
      answer = jsonDecode((r.stdout as String).trim().split('\n').last);
    } catch (_) {
      throw AnvilError((r.stderr as String).trim().isEmpty ? 'Anvil gave no answer.' : (r.stderr as String).trim());
    }
    if (answer is Map && answer['error'] != null) throw AnvilError(answer['error'] as String);
    return answer;
  }
}

String human(num? bytes) {
  final mib = (bytes ?? 0) / 1048576;
  if (mib >= 1024) return '${(mib / 1024).toStringAsFixed(1)} GiB';
  if (mib > 0 && mib < 1) return 'under 1 MiB';
  return '${mib.round()} MiB';
}
