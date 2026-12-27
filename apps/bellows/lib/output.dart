// Where the words go: typed by `bellows __type` (runner/typer.cc), or onto
// the clipboard with wl-copy. Both take them on stdin, never as arguments.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'text.dart';

enum Typed {
  done,

  /// Something changed part way: stop, and offer it on the clipboard.
  interrupted,

  /// The compositor can't take a virtual keyboard.
  unavailable,
}

abstract class Output {
  /// Types [text] a piece at a time, asking [stillThere] before each.
  Future<Typed> type(String text, Future<bool> Function() stillThere);
  Future<bool> copy(String text);
}

class SystemOutput implements Output {
  SystemOutput({String? typer}) : typer = typer ?? Platform.resolvedExecutable;

  final String typer;

  @override
  Future<Typed> type(String text, Future<bool> Function() stillThere) async {
    Process? p;
    try {
      p = await Process.start(typer, ['__type']);
      p.stderr.drain<void>();
      final replies = StreamIterator(p.stdout.transform(utf8.decoder).transform(const LineSplitter()));
      Future<String?> reply() async =>
          await replies.moveNext().timeout(const Duration(seconds: 5)) ? replies.current : null;
      if (await reply() != 'ready') return Typed.unavailable;
      for (final piece in chunks(text)) {
        if (!await stillThere()) return Typed.interrupted;
        final bytes = utf8.encode(piece);
        p.stdin.add(utf8.encode('${bytes.length}\n'));
        p.stdin.add(bytes);
        await p.stdin.flush();
        if (await reply() != 'ok') return Typed.interrupted;
      }
      await p.stdin.close();
      await p.exitCode.timeout(const Duration(seconds: 5));
      // Keys sent while the screen locks go nowhere.
      return await stillThere() ? Typed.done : Typed.interrupted;
    } catch (_) {
      return Typed.unavailable;
    } finally {
      p?.kill();
    }
  }

  @override
  Future<bool> copy(String text) async {
    try {
      final p = await Process.start('wl-copy', ['--type', 'text/plain;charset=utf-8']);
      p.stdin.add(utf8.encode(text));
      await p.stdin.close();
      // wl-copy stays behind to serve the clipboard; its parent part returns.
      return await p.exitCode.timeout(const Duration(seconds: 3)) == 0;
    } catch (_) {
      return false;
    }
  }
}
