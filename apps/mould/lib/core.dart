// The window's line to `mould`: one command, one JSON answer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class MouldError implements Exception {
  MouldError(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class Core {
  /// One command; `input` goes to its standard input.
  Future<dynamic> run(List<String> args, {String? input});

  /// What `anvil` would install for these words. Changes nothing.
  Future<Map<String, dynamic>> anvilPlan(List<String> args);

  /// Installs through Anvil, which asks for the password.
  Future<void> anvil(List<String> args);
}

class ProcessCore implements Core {
  /// Beside the window, unless told otherwise.
  static String get program {
    final env = Platform.environment['MOULD_CORE'];
    if (env != null && env.isNotEmpty) return env;
    final beside = '${File(Platform.resolvedExecutable).parent.path}/mould';
    return File(beside).existsSync() ? beside : 'mould';
  }

  @override
  Future<dynamic> run(List<String> args, {String? input}) async {
    final int code;
    final String out, err;
    try {
      final child = await Process.start(program, [...args, '--json']);
      if (input != null) child.stdin.write(input);
      // A command that refused early has stopped reading.
      unawaited(child.stdin.close().catchError((Object _) {}));
      final streams = await Future.wait([child.stdout.transform(utf8.decoder).join(), child.stderr.transform(utf8.decoder).join()]);
      (out, err, code) = (streams[0], streams[1], await child.exitCode);
    } on ProcessException {
      throw MouldError('Mould\'s engine could not be started ($program).');
    }
    if (code == 0 && out.trim().isEmpty) return null;
    dynamic answer;
    try {
      answer = jsonDecode(out.trim().split('\n').last);
    } catch (_) {
      throw MouldError(err.trim().isEmpty ? 'Mould gave no answer.' : err.trim());
    }
    if (answer is Map && answer['error'] != null) throw MouldError(answer['error'] as String);
    return answer;
  }

  @override
  Future<Map<String, dynamic>> anvilPlan(List<String> args) async => await _anvil([...args, '--dry-run']) as Map<String, dynamic>;

  @override
  Future<void> anvil(List<String> args) => _anvil([...args, '--yes']);

  Future<dynamic> _anvil(List<String> args) async {
    final ProcessResult r;
    try {
      r = await Process.run('anvil', [...args, '--json']);
    } on ProcessException {
      throw MouldError('Anvil isn\'t installed, so nothing was installed.');
    }
    dynamic answer;
    try {
      answer = jsonDecode((r.stdout as String).trim().split('\n').last);
    } catch (_) {}
    if (r.exitCode == 0 && answer != null) return answer;
    final said = answer is Map ? answer['error'] : null;
    throw MouldError('Anvil: ${said ?? '${r.stdout}${r.stderr}'.trim()}');
  }
}
