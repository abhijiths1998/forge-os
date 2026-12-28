// Step 1's proof, against real engines: start, first picture, key to picture,
// scrolling, zoom, memory, clipboard, undo, and one engine dying.
//   FOUNDRY_ENGINE=build/proto/foundry-engine dart run tool/proof.dart [--unboxed]
import 'dart:async';
import 'dart:io';

import 'package:foundry/engine/engine.dart';

const twips = 512 * 15; // 100 % at dpr 1: 15 twips a pixel

int rss(int pid) {
  try {
    for (final l in File('/proc/$pid/status').readAsLinesSync()) {
      if (l.startsWith('VmRSS:')) return int.parse(l.split(RegExp(r'\s+'))[1]) ~/ 1024;
    }
  } catch (_) {}
  return 0;
}

/// The engine inside bwrap: the largest process below [pid].
int treeRss(int pid) {
  var best = rss(pid);
  try {
    for (final c in File('/proc/$pid/task/$pid/children').readAsStringSync().trim().split(' ')) {
      if (c.isNotEmpty) {
        final r = treeRss(int.parse(c));
        if (r > best) best = r;
      }
    }
  } catch (_) {}
  return best;
}

/// Waits until no tile has arrived for [quiet].
Future<({int count, Duration last})> settle(Engine e, Stopwatch w,
    {Duration quiet = const Duration(milliseconds: 250), Duration limit = const Duration(seconds: 30)}) async {
  var count = 0;
  var last = w.elapsed;
  final sub = e.tiles.listen((_) {
    count++;
    last = w.elapsed;
  });
  final begin = w.elapsed;
  while (w.elapsed - begin < limit) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (count > 0 && w.elapsed - last > quiet) break;
  }
  await sub.cancel();
  return (count: count, last: last);
}

Future<(Engine, Stopwatch)> open(EngineSpec spec, String url) async {
  final w = Stopwatch()..start();
  final dir = Directory.systemTemp.createTempSync('foundry-proof-');
  final e = await Engine.start(spec, dir, url);
  final first = await e.events.firstWhere((v) => v['ev'] == 'loaded' || v['ev'] == 'failed' || v['ev'] == 'exit');
  if (first['ev'] != 'loaded') {
    stderr.writeln('engine failed: $first\n${e.errors.join()}');
    exit(1);
  }
  return (e, w);
}

Future<void> main(List<String> args) async {
  final spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path, boxed: !args.contains('--unboxed'));
  final (e, w) = await open(spec, 'private:factory/swriter');
  print('start and load (new document): ${w.elapsedMilliseconds} ms');
  e.view(twips, 0, 0, 1600, 900);
  var s = await settle(e, w);
  print('first picture: ${s.last.inMilliseconds} ms from start, ${s.count} tiles');

  // Key to picture: from posting a letter to the last tile it changed.
  final times = <int>[];
  for (var i = 0; i < 30; i++) {
    final from = w.elapsedMicroseconds;
    final got = Completer<void>();
    final sub = e.tiles.listen((_) {
      if (!got.isCompleted) got.complete();
    });
    final ch = 'abcdefghij'.codeUnitAt(i % 10);
    e.key(0, ch, 512 + i % 10);
    e.key(1, ch, 512 + i % 10);
    await got.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    times.add((w.elapsedMicroseconds - from) ~/ 1000);
    await sub.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
  times.sort();
  print('key to picture: median ${times[times.length ~/ 2]} ms, p95 ${times[(times.length * 0.95).floor()]} ms');

  // Undo, then copy what was typed.
  e.uno('.uno:SelectAll');
  var clip = await e.copy();
  final typed = clip['text/plain;charset=utf-8'] ?? '';
  print('typed and copied: ${typed.length} chars "${typed.trim()}" (html ${clip['text/html']?.length ?? 0} bytes, rtf ${clip['text/rtf']?.length ?? 0})');
  e.uno('.uno:Undo');
  e.uno('.uno:SelectAll');
  clip = await e.copy();
  print('after undo: ${(clip['text/plain;charset=utf-8'] ?? '').trim().length} chars');

  // A long document to scroll through.
  e.uno('.uno:SelectAll');
  e.paste({'text/plain;charset=utf-8': List.generate(1200, (i) => 'Paragraph $i of a long document, written to be scrolled through quickly.').join('\n')});
  await settle(e, w, quiet: const Duration(milliseconds: 800));
  e.send(['state']);
  final size = await e.events.firstWhere((v) => v['ev'] == 'size');
  final height = (size['h'] as int) * 512 ~/ twips;
  print('long document: ${height}px tall');
  var frames = 0, tiles = 0;
  final sub = e.tiles.listen((_) => tiles++);
  final from = w.elapsedMilliseconds;
  for (var y = 0; y < height - 900 && frames < 40; y += 700) {
    final got = Completer<void>();
    final one = e.tiles.listen((t) {
      if (!got.isCompleted && t.row == (y + 899) ~/ 512) got.complete();
    });
    e.view(twips, 0, y, 1600, 900);
    await got.future.timeout(const Duration(milliseconds: 500), onTimeout: () {});
    await one.cancel();
    frames++;
  }
  await sub.cancel();
  print('scrolling: ${(w.elapsedMilliseconds - from) / frames} ms per 700 px step ($frames steps, $tiles tiles)');

  // Zoom to 200 % at dpr 1.5.
  var z = w.elapsedMilliseconds;
  e.view(512 * 15 ~/ 3, 0, 0, 2400, 1350);
  s = await settle(e, w);
  print('zoom to 300 %: all visible sharp after ${s.last.inMilliseconds - z} ms (${s.count} tiles)');
  print('memory: engine ${treeRss(e.pid)} MB, with a 1200-paragraph document');

  // Another document beside it, then the first one is killed.
  final (b, bw) = await open(spec, 'private:factory/scalc');
  print('second engine (sheet): ${bw.elapsedMilliseconds} ms, ${treeRss(b.pid)} MB');
  e.kill();
  print('killed the first: exit ${await e.exitCode}');
  b.view(twips, 0, 0, 1200, 800);
  s = await settle(b, bw);
  print('the second still draws: ${s.count} tiles');
  await b.close();
  final (i, iw) = await open(spec, 'private:factory/simpress');
  print('third engine (slides): ${iw.elapsedMilliseconds} ms, ${treeRss(i.pid)} MB');
  await i.close();
  exit(0);
}
