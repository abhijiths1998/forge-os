// Byte flips and truncations over one good file of each format, the same every
// run. The parsers may refuse; they may not throw anything else, hang, or
// write outside their folder. About a minute.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smelter/core/analyse.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/inspect.dart';

import 'fixtures.dart';

const rounds = 240, boxedEvery = 24;

/// Flips, a truncation, or both; half the flips near the start, where the
/// headers are.
Uint8List mutate(List<int> good, Random r) {
  var b = Uint8List.fromList(good);
  final kind = r.nextInt(4);
  if (kind != 0) {
    for (var i = 1 + r.nextInt(8); i > 0; i--) {
      final at = switch (r.nextInt(4)) {
        0 => r.nextInt(min(b.length, 128)),
        1 => r.nextInt(min(b.length, 1024)),
        2 => b.length - 1 - r.nextInt(min(b.length, 512)),
        _ => r.nextInt(b.length),
      };
      b[at] = r.nextBool() ? b[at] ^ (1 << r.nextInt(8)) : const [0, 1, 0x7f, 0x80, 0xff][r.nextInt(5)];
    }
  }
  if (kind == 0 || (kind == 3 && r.nextBool())) b = b.sublist(0, r.nextInt(b.length));
  return b;
}

/// The same inside a tar, with header checksums made right again so the
/// damage reaches the reader.
Uint8List mutateTar(Uint8List good, Random r) {
  final b = mutate(good, r);
  for (var at = 0; at + 512 <= b.length; at += 512) {
    if (String.fromCharCodes(b, at + 257, at + 262) != 'ustar') continue;
    var sum = 0;
    for (var i = 0; i < 512; i++) {
      sum += i >= 148 && i < 156 ? 32 : b[at + i];
    }
    b.setAll(at + 148, utf8.encode('${sum.toRadixString(8).padLeft(6, '0')}\u0000 '));
  }
  return b;
}

void main() {
  test('fuzz every format', () async {
    await buildCli();
    final box = Box(pacman: false);
    addTearDown(box.dispose);
    final env = box.envWith(limits: const Limits(maxTotal: 64 << 20, ratioFloor: 16 << 20, time: Duration(seconds: 20)));
    Uint8List zst(List<int> b) {
      File('${box.dir}/z').writeAsBytesSync(b);
      return Process.runSync('zstd', ['-q', '-c', '${box.dir}/z'], stdoutEncoding: null).stdout as Uint8List;
    }

    final image = File(await appImage(box, 'a.AppImage', helloRoot)).readAsBytesSync();
    final pkg = tar([
      T('.PKGINFO', data: 'pkgname = hello\npkgver = 1.0-1\n'),
      T('.INSTALL', data: 'post_install() { :; }\n'),
      T.exe('usr/bin/hello', 'x'),
      T.link('usr/bin/h', 'hello'),
    ]);
    final data = tar(helloFiles());
    final files = cpio([('./usr/bin/hello', 0x81ed, utf8.encode('#!/bin/sh\n')), ('./usr/bin/h', 0xa1ff, utf8.encode('hello'))]);
    Uint8List debWith(List<int> payload) => deb(rawData: gzip.encode(payload));
    final good = <String, Uint8List Function(Random)>{
      'appimage': (r) => mutate(image, r),
      'flatpakref': (r) => mutate(
          utf8.encode('[Flatpak Ref]\nName=org.a.B\nUrl=https://x.org/r\nBranch=stable\nGPGKey=abc\n'), r),
      'flatpak': (r) => mutate(File('test/fixtures/hello.flatpak').readAsBytesSync(), r),
      'arch': (r) => r.nextBool() ? mutate(zst(pkg), r) : zst(mutateTar(pkg, r)),
      'deb': (r) => r.nextBool() ? mutate(debWith(data), r) : debWith(mutateTar(data, r)),
      'rpm': (r) => r.nextBool()
          ? mutate(rpmOf('hello', gzip.encode(files)), r)
          : rpmOf('hello', gzip.encode(mutate(files, r))),
      'exe': (r) => mutate(exe(), r),
      'msi': (r) => mutate(msi(), r),
      'apk': (r) => r.nextBool()
          ? mutate(zip({'AndroidManifest.xml': androidManifest('a.b', '1')}), r)
          : zip({'AndroidManifest.xml': mutate(androidManifest('a.b', '1'), r)}),
      'dmg': (r) => mutate([...List.filled(600, 1), ...ascii.encode('koly'), ...List.filled(508, 0)], r),
    };

    // Everything under the test's folder that a run must not add to.
    Set<String> outside() => Directory(box.dir)
        .listSync(recursive: true, followLinks: false)
        .map((e) => e.path.substring(box.dir.length + 1))
        .where((p) => !p.startsWith('home/.cache') && p != 'z' && p != 'calls')
        .toSet();

    final clock = Stopwatch()..start();
    final failures = <String>[];
    var cases = 0, refused = 0, boxed = 0, slowest = 0;
    var seed = 0;
    for (final MapEntry(key: format, value: make) in good.entries) {
      for (var i = 0; i < rounds; i++) {
        final bytes = make(Random(seed++));
        final path = box.file('case', bytes);
        final before = i % boxedEvery == 0 ? outside() : null;
        final one = Stopwatch()..start();
        try {
          final info = await analyse(path, 'case', env);
          if (info.refusal.isNotEmpty) refused++;
          // What the box would answer must always be taken or refused cleanly.
          Info.fromBox(path, bytes.length, jsonDecode(jsonEncode(info.boxJson())));
          if (before != null) {
            await inspect(path, env);
            boxed++;
            final added = outside().difference(before);
            if (added.isNotEmpty) failures.add('$format seed ${seed - 1} wrote $added');
          }
        } on Refused {
          refused++;
        } catch (e) {
          failures.add('$format seed ${seed - 1}: ${'$e'.split('\n').first}');
        }
        cases++;
        slowest = max(slowest, one.elapsedMilliseconds);
      }
      expect(Directory('${box.dir}/home/.cache/smelter').listSync(), isEmpty, reason: '$format left files behind');
    }
    // ignore: avoid_print
    print('fuzz: $cases cases ($boxed also boxed), $refused refused, ${failures.length} failures, '
        'slowest $slowest ms, ${clock.elapsed.inSeconds} s');
    expect(failures.take(20), isEmpty);
    expect(slowest, lessThan(15000));
  }, timeout: const Timeout(Duration(minutes: 8)));
}
