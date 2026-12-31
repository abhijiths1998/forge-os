// One crafted file per hole an attack found, and the box and the root helper
// themselves. Nothing here installs anything.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smelter/core/archive.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/box.dart';
import 'package:smelter/core/inspect.dart';
import 'package:smelter/core/install.dart';

import 'fixtures.dart';

void main() {
  late Box box;
  setUpAll(buildCli);
  setUp(() => box = Box());
  tearDown(() => box.dispose());

  void quiet(String _) {}
  Future<Info> look(String name, List<int> bytes) => inspect(box.file(name, bytes), box.env);

  String zst(List<int> plain) {
    final path = box.file('p.tar', plain);
    expect(Process.runSync('zstd', ['-q', '-f', path, '-o', '$path.zst']).exitCode, 0);
    return '$path.zst';
  }

  Future<Info> arch(List<T> more) => inspect(
      zst(tar([T('.PKGINFO', data: 'pkgname = hello\npkgver = 1.0-1\n'), ...more, T.exe('usr/bin/hello', 'x')])), box.env);

  String pax(String key, String value) {
    var n = key.length + value.length + 3;
    n += '$n'.length;
    return '$n $key=$value\n';
  }

  const script = 'post_install() { evil; }\n';

  group('Arch metadata cannot be hidden', () {
    test('C1: a link claiming contents would swallow the next entry', () async {
      final info = await arch([T('x', type: '2', link: 'y', claim: 1024), T('.INSTALL', data: script)]);
      expect(info.refusal, contains('claims to have contents'));
    });

    test('C2: a pax header renaming an entry to .INSTALL', () async {
      final info = await arch([
        T('PaxHeaders/x', type: 'x', data: pax('GNU.sparse.name', '.INSTALL')),
        T('harmless', data: script),
      ]);
      expect(info.refusal, contains('extended header'));
      expect((await arch([T('g', type: 'g', data: pax('path', '.INSTALL')), T('a', data: 'b')])).refusal,
          contains('will not guess'));
    });

    test('C3: a second .INSTALL or .PKGINFO, or a second name', () async {
      expect((await arch([T('.INSTALL', data: 'true\n'), T('./.INSTALL', data: script)])).refusal, contains('twice'));
      expect((await arch([T('.PKGINFO', data: 'pkgname = other\npkgver = 2-1\n')])).refusal, contains('twice'));
      final two = await inspect(
          zst(tar([T('.PKGINFO', data: 'pkgname = hello\npkgname = sudo\npkgver = 1-1\n')])), box.env);
      expect(two.installable, isFalse);
    });

    test('C3: an ordinary package still reads, with pacman agreeing', () async {
      final info = await arch([T('.INSTALL', data: script)]);
      expect([info.refusal, info.name, info.version], ['', 'hello', '1.0-1']);
      expect(info.script, contains('evil'));
    });

    test('the same record twice is read, two answers are refused', () {
      // "18 path=usr/bin/a\n": the length counts itself.
      List<int> rec(String v) => utf8.encode('${v.length + 9} path=$v\n');
      final one = rec('usr/bin/a'), other = rec('usr/bin/b');
      expect(paxRecords(Uint8List.fromList([...one, ...one])), {'path': 'usr/bin/a'});
      expect(() => paxRecords(Uint8List.fromList([...one, ...other])), throwsA(isA<Refused>()));
    });

    test('this system\'s own packages are not refused', () async {
      final cache = Directory('/var/cache/pacman/pkg');
      if (!cache.existsSync()) return;
      final real = cache.listSync().whereType<File>().where((f) => f.path.endsWith('.zst') && f.lengthSync() < 3 << 20).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      final picked = [for (var i = 0; i < real.length; i += max(1, real.length ~/ 25)) real[i]];
      final refused = <String>[];
      for (final f in picked) {
        final info = await inspect(f.path, box.env);
        if (info.refusal.isNotEmpty) refused.add('${f.path.split('/').last}: ${info.refusal}');
      }
      // ignore: avoid_print
      print('${picked.length} real packages read, ${refused.length} refused');
      expect(refused, isEmpty);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });

  test('C4: an rpm whose payload is a listing of host files is not read', () async {
    final mtree = utf8.encode('#mtree\n./leak type=file content=/etc/passwd\n');
    final info = await look('x.rpm', rpmOf('leak', gzip.encode(mtree)));
    expect(info.refusal, contains('cpio'));
    expect(info.files, isEmpty);
    // And a plain one of the same shape is fine.
    final good = await look('y.rpm', rpmOf('ok', gzip.encode(cpio([('./usr/bin/ok', 0x81ed, utf8.encode('#!/bin/sh\n'))]))));
    expect(good.refusal, '');
  });

  test('C5/C6: pacman and pkexec by absolute path, never from PATH', () async {
    for (final n in ['pacman', 'pkexec', 'bwrap']) {
      box.stub(n, 'echo "FROM PATH" >> "\$STUBLOG"; exit 1');
    }
    final info = await look('a.pkg.tar.zst', archPkg(box, 'hello'));
    await Engine(box.env).install(info, quiet);
    expect(box.calls.where((c) => c.contains('FROM PATH')), isEmpty);
    expect(box.calls.where((c) => c.startsWith('pkexec')).single, predicate<String>((s) => s.startsWith('pkexec /usr/lib/smelter/smelter-root install hello ')));
  });

  group('H1: flatpakref', () {
    const good = '[Flatpak Ref]\nName=org.example.Hello\nUrl=https://good.example.org/repo\n';

    test('repeated keys or sections are refused', () async {
      for (final body in [
        '${good}Url=https://evil.example.org/repo\n',
        '$good[Flatpak Ref]\nUrl=https://evil.example.org/repo\n',
        '$good[Other]\nA=b\n[Other]\nA=c\n',
        '${good}RuntimeRepo=http://plain.example.org/x\n',
      ]) {
        expect((await look('x.flatpakref', utf8.encode(body))).installable, isFalse, reason: body);
      }
    });

    test('only its own section counts, the sources are shown, and Flatpak gets a rewritten file', () async {
      final info = await look(
          'x.flatpakref',
          utf8.encode('${good}RuntimeRepo=https://dl.example.org/r.flatpakrepo\nSuggestRemoteName=flathub\n'
              '[Decoy]\nUrl=https://evil.example.org/repo\nName=org.evil.App\n'));
      expect(info.package, 'org.example.Hello');
      expect(info.steps.join(' '), allOf(contains('https://good.example.org/repo'), contains('r.flatpakrepo'), isNot(contains('evil'))));
      await Engine(box.env).install(info, quiet);
      final seen = File('${box.dir}/ref-seen').readAsStringSync();
      expect(seen, isNot(anyOf(contains('evil'), contains('Decoy'), contains('SuggestRemoteName'))));
      expect(seen, contains('Url=https://good.example.org/repo'));
    });
  });

  test('H2: absurd paths and links', () async {
    final deep = 'opt/${'a/' * 100}x';
    final long = 'opt/${'a' * 5000}';
    for (final entries in [
      [T(deep, data: 'x')],
      [T('PaxHeaders/y', type: 'x', data: pax('path', long)), T('short', data: 'x')],
      [T('PaxHeaders/y', type: 'x', data: pax('linkpath', long)), T.link('opt/l', 'x')],
    ]) {
      expect((await look('x.deb', deb(data: entries))).refusal, contains('long or deep'));
    }
  });

  test('H3: an rpm header that expands without end', () async {
    // 100000 strings read from one long store: megabytes from a few bytes.
    final store = Uint8List.fromList([for (var i = 0; i < 300000; i++) i % 200 == 199 ? 0 : 65]);
    Uint8List be(int v) => Uint8List.fromList([v >> 24, v >> 16 & 255, v >> 8 & 255, v & 255]);
    final header = [0x8e, 0xad, 0xe8, 0x01, 0, 0, 0, 0, ...be(1), ...be(store.length), ...be(1000), ...be(8), ...be(0), ...be(100000), ...store];
    final path = box.file('h', header);
    final f = File(path).openSync();
    addTearDown(f.closeSync);
    expect(() => readRpmHeader(f, 0, {1000}), returnsNormally, reason: '1500 strings are fine');
    final many = Uint8List.fromList([for (var i = 0; i < 600000; i++) 0]);
    final big = Uint8List(9 << 20)..fillRange(0, 9 << 20, 65);
    File(path).writeAsBytesSync([0x8e, 0xad, 0xe8, 0x01, 0, 0, 0, 0, ...be(1), ...be(big.length), ...be(1000), ...be(8), ...be(0), ...be(2), ...big]);
    expect(many.length, 600000);
    final g = File(path).openSync();
    addTearDown(g.closeSync);
    expect(() => readRpmHeader(g, 0, {1000}), throwsA(isA<Refused>()));
    expect(readRpmHeader(g, 0, const {}).$1, isEmpty, reason: 'unused tags are not decoded');
  });

  test('H4: an Android string pool of overlapping giants is not decoded', () {
    // 20000 offsets, all at one 30000 character string: 600 MB if decoded.
    const count = 20000, text = 30000;
    final data = 2 + 2 + text + 1;
    final pool = 28 + count * 4 + data + (4 - data % 4) % 4;
    final b = Uint8List(8 + pool), d = ByteData.sublistView(b);
    void u32(int at, int v) => d.setUint32(at, v, Endian.little);
    u32(0, 0x00080003);
    u32(4, b.length);
    u32(8, 0x001c0001);
    u32(12, pool);
    u32(16, count);
    u32(24, 0x100);
    u32(28, 28 + count * 4);
    b.setAll(8 + 28 + count * 4, [0xf5, 0x30, 0xf5, 0x30, ...List.filled(text, 65), 0]);
    final before = ProcessInfo.currentRss;
    final clock = Stopwatch()..start();
    expect(readAndroidManifest(b), isEmpty);
    expect(clock.elapsedMilliseconds, lessThan(500));
    expect(ProcessInfo.currentRss - before, lessThan(100 << 20));
  });

  group('H5: the same name is not the same program', () {
    test('a different AppImage says what it replaces and must be chosen', () async {
      final a = await appImage(box, 'a.AppImage', helloRoot);
      final engine = Engine(box.env);
      final first = await engine.install(await inspect(a, box.env), quiet);
      final b = await appImage(box, 'b.AppImage', (r) {
        helloRoot(r);
        File('$r/other').writeAsStringSync('different');
      });
      final info = await inspect(b, box.env);
      expect(info.id, first.id);
      expect(info.replaces, allOf(contains('replaces "Hello Image"'), contains(a), contains(first.installedAt.substring(0, 10))));
      expect(info.choices.map((c) => c.id), ['replace']);
      await expectLater(engine.install(info, quiet), throwsA(isA<Refused>()));
      expect((await engine.install(info, quiet, choice: 'replace')).sha256, info.sha256);
    });

    test('a different setup.exe gets a prefix of its own', () async {
      final engine = Engine(box.env);
      final first = await engine.install(await look('setup.exe', exe()), quiet);
      File('${first.env['WINEPREFIX']}/mine').writeAsStringSync('keep');
      final info = await look('setup.exe', Uint8List.fromList([...exe(), 1]));
      expect(info.replaces, isNotEmpty);
      final second = await engine.install(info, quiet);
      expect(second.id, '${first.id}-2');
      expect(second.env['WINEPREFIX'], isNot(first.env['WINEPREFIX']));
      expect(File('${first.env['WINEPREFIX']}/mine').existsSync(), isTrue);
      expect(engine.list(), hasLength(2));
    });
  });

  test('H6: a package called like a staging folder survives', () async {
    final engine = Engine(box.env);
    final other = await engine.install(await look('a.deb', deb(name: 'hello.new')), quiet);
    await engine.install(await look('b.deb', deb()), quiet);
    expect(File('${engine.appDir(other.id)}/root/opt/hello/hello').existsSync(), isTrue);
    expect(Directory('${box.env.root}/staging').listSync(), isEmpty);
  });

  group('H7: the bundle\'s own ref', () {
    test('a decoy earlier in the file is not believed', () async {
      final info = await look(
          'x.flatpak',
          bundle([
            ('aaa', 'app/org.evil.Decoy/x86_64/stable\u0000'),
            ('ref', 'app/org.example.Hello/x86_64/stable'),
          ]));
      expect([info.refusal, info.package, info.version], ['', 'org.example.Hello', 'stable']);
      expect((await look('y.flatpak', bundle([('ref', 'app/org.a.B/x86_64/s'), ('ref', 'app/org.c.D/x86_64/s')]))).installable,
          isFalse);
    });

    test('something else arriving instead is reported, and nothing is removed', () async {
      File('${box.dir}/installs-other').writeAsStringSync('');
      final info = await inspect(File('test/fixtures/hello.flatpak').absolute.path, box.env);
      await expectLater(Engine(box.env).install(info, quiet),
          throwsA(predicate((e) => '$e'.contains('Instead there is now org.evil.Other') && '$e'.contains('Nothing was removed'))));
      expect(box.calls.where((c) => c.startsWith('flatpak uninstall')), isEmpty);
      expect(Engine(box.env).list(), isEmpty);
    });
  });

  test('M1: opening a deb asks Flatpak for nothing', () async {
    final info = await look('hello.deb', deb());
    expect(info.alternatives.map((a) => a.name), contains('org.example.Hello'));
    expect(box.calls.where((c) => c.startsWith('flatpak')), isEmpty);
  });

  test('M2: a picture that would fill the memory is not passed on', () async {
    final bomb = Uint8List.fromList(png)
      ..setAll(16, [0, 0, 0x75, 0x30, 0, 0, 0x75, 0x30]); // 30000 x 30000
    expect(smallPng(bomb), isFalse);
    final path = await appImage(box, 'p.AppImage', (r) {
      helloRoot(r);
      File('$r/hello.png').writeAsBytesSync(bomb);
    });
    expect((await inspect(path, box.env)).icon, isNull);
    expect((await look('a.deb', deb(data: [
      for (final e in helloFiles())
        if (e.name.endsWith('.png')) T(e.name, bytes: bomb) else e,
    ]))).icon, isNull);
  });

  test('M3: hidden characters are taken out', () {
    for (final c in ['\u00ad', '\u061c', '\u180e', '\u2060', '\u206f', '\u202e', '\ufff9', '\u{e0041}', '\u0085']) {
      expect(clean('a${c}b'), 'a b', reason: c.runes.first.toRadixString(16));
    }
  });

  group('squashfs listing forgery', () {
    test('forged lines in a file name change neither names nor links', () async {
      final path = await appImage(box, 'f.AppImage', (r) {
        helloRoot(r);
        // The "0/0" of a forged line is a folder and a name in it.
        File('$r/n\n-rw-r--r-- 0/0 1 2020-01-01 00:00 squashfs-root')
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
        File('$r/z\nlrwxrwxrwx 0/0 1 2020-01-01 00:00 squashfs-root/a.desktop -> etc').createSync(recursive: true);
      });
      final info = await inspect(path, box.env);
      expect(info.installable ? info.name : info.refusal, anyOf('Hello Image', contains('mislead')));
    });

    test('a name that leaves a stray line is refused', () async {
      final path = await appImage(box, 'g.AppImage', (r) {
        helloRoot(r);
        File('$r/a\nstray').writeAsStringSync('x');
      });
      expect((await inspect(path, box.env)).refusal, contains('mislead'));
    });
  });

  group('bombs and traversal in every format', () {
    final zeros = List.filled(8 << 20, 0);
    Env small() => box.envWith(limits: const Limits(maxTotal: 4 << 20, ratioFloor: 1 << 20));

    test('xz, bzip2, gzip and zstd', () async {
      for (final tool in ['xz', 'bzip2', 'gzip', 'zstd']) {
        final plain = box.file('bomb.tar', tar([T('opt/zeros', bytes: zeros)]));
        final packed = Process.runSync(tool, ['-c', plain], stdoutEncoding: null).stdout as List<int>;
        final d = ar({
          'debian-binary': ascii.encode('2.0\n'),
          'control.tar.gz': gzip.encode(tar([T('./control', data: 'Package: bomb\n')])),
          'data.tar.x': packed,
        });
        final info = await inspect(box.file('$tool.deb', d), small());
        expect(info.refusal, anyOf(contains('more than'), contains('bomb')), reason: tool);
        final asArch = await inspect(box.file('$tool.pkg.tar', packed), small());
        expect(asArch.refusal, anyOf(contains('more than'), contains('bomb')), reason: '$tool arch');
        final r = await inspect(box.file('$tool.rpm', rpmOf('bomb', packed)), small());
        expect(r.refusal, anyOf(contains('more than'), contains('bomb')), reason: '$tool rpm');
      }
    });

    test('a zip entry that lies about its size', () async {
      final bytes = zip({'AndroidManifest.xml': zeros});
      // Claim 10 bytes unpacked, in both headers.
      final d = ByteData.sublistView(bytes);
      for (var i = 0; i + 46 < bytes.length; i++) {
        final sig = d.getUint32(i, Endian.little);
        if (sig == 0x04034b50) d.setUint32(i + 22, 10, Endian.little);
        if (sig == 0x02014b50) d.setUint32(i + 24, 10, Endian.little);
      }
      expect((await look('lie.apk', bytes)).refusal, contains('far more than it says'));
    });

    test('traversal', () async {
      final cases = {
        'x.rpm': rpmOf('x', gzip.encode(cpio([('../../evil', 0x81a4, [1])]))),
        'y.rpm': rpmOf('y', gzip.encode(cpio([('/etc/evil', 0x81a4, [1])]))),
        'x.deb': deb(data: [T('../evil', data: 'x')]),
        'x.apk': zip({'AndroidManifest.xml': androidManifest('a.b', '1'), '../../evil': [1]}),
        'y.apk': zip({'AndroidManifest.xml': androidManifest('a.b', '1'), '/etc/evil': [1]}),
      };
      for (final e in cases.entries) {
        final info = await look(e.key, e.value);
        expect(info.refusal, anyOf(contains('outside'), contains('absolute')), reason: e.key);
      }
      expect((await arch([T('usr/../../evil', data: 'x')])).refusal, contains('outside'));
    });
  });

  group('the box', () {
    Future<BoxResult> inside(String script, {BoxLimits limits = const BoxLimits(), Env? env}) async {
      final work = Directory('${box.dir}/work')..createSync();
      final file = box.file('seen', utf8.encode('the file'));
      return runBox(env ?? box.env, ['/usr/bin/bash', '-c', script], file: file, work: work.path, limits: limits);
    }

    test('no network, no home, no system but /usr, one file, one writable folder', () async {
      File('${box.dir}/home/secret').writeAsStringSync('s');
      final r = await inside('tail -n +3 /proc/net/dev | cut -d: -f1; echo --; ls -A /home /home/box /etc; echo --; '
          'cat /in/file; echo; echo --; for f in /in/file /usr/x /x /etc/x /home/box/x /work/x /tmp/x; do '
          '(echo a > \$f) 2>/dev/null && echo "wrote \$f"; done; ls ${box.dir}/home 2>&1 | head -1; env | sort');
      final text = utf8.decode(r.out), parts = text.split('--\n');
      expect(parts[0].trim(), 'lo');
      expect(parts[1], allOf(isNot(contains('passwd')), isNot(contains('doomedl')), contains('ld.so.cache')));
      expect(parts[2].trim(), 'the file');
      expect(RegExp(r'wrote (\S+)').allMatches(parts[3]).map((m) => m[1]).toSet(), {'/home/box/x', '/work/x', '/tmp/x'});
      expect(parts[3], contains('No such file'));
      expect(parts[3], isNot(contains('STUBLOG')), reason: 'the environment is not passed in');
    });

    test('memory, processes, /tmp and file size are held', () async {
      const limits = BoxLimits(memory: 256 << 20, tasks: 32, tmp: 16 << 20);
      final r = await inside(
          'dd if=/dev/zero of=/dev/null bs=512M count=1 2>&1 | head -1; echo --; '
          // Not bash's own jobs: it retries a refused fork for seconds, and
          // gives up on the whole script when a job ends meanwhile.
          'perl -e "for (1..80) { \\\$p = fork; last if !defined \\\$p; if (!\\\$p) { sleep 60; exit } push @k, \\\$p } '
          'print scalar(@k), qq(\\n); kill 9, @k"; echo --; '
          'dd if=/dev/zero of=/tmp/big bs=1M count=64 2>&1 | grep -o "No space.*"',
          limits: limits);
      final parts = utf8.decode(r.out).split('--\n');
      expect(parts[0], contains('memory exhausted'));
      expect(int.parse(parts[1].trim()), inInclusiveRange(16, 31));
      expect(parts[2], contains('No space'));
      final f = await inside('dd if=/dev/zero of=/work/f bs=1M count=100 2>/dev/null; stat -c %s /work/f',
          env: box.envWith(limits: const Limits(maxTotal: 1 << 20)));
      expect(int.parse(utf8.decode(f.out).trim()), 65 << 20);
    });

    test('the clock and the size of the answer', () async {
      await expectLater(inside('sleep 30', env: box.envWith(limits: const Limits(time: Duration(seconds: 1)))),
          throwsA(predicate((e) => '$e'.contains('too long'))));
      await expectLater(inside('head -c 4000000 /dev/zero', limits: const BoxLimits(output: 1 << 20)),
          throwsA(predicate((e) => '$e'.contains('more output'))));
    });

    test('a systemd scope is used where there is one', () async {
      box.stub('systemd-run', 'while [ "\$1" != -- ]; do shift; done; shift; exec "\$@"', system: true);
      final env = box.envWith(vars: {'XDG_RUNTIME_DIR': box.dir});
      final command = await boxCommand(env, ['x'], work: box.dir);
      expect(command.first, endsWith('/usr/bin/systemd-run'));
      expect(command, containsAll(['MemoryMax=${2 << 30}', 'MemorySwapMax=0', 'TasksMax=64']));
    });

    test('without bubblewrap nothing is read, not even unboxed', () async {
      Link('${box.dir}/root/usr/bin/bwrap').deleteSync();
      await expectLater(look('a.deb', deb()), throwsA(predicate((e) => '$e'.contains('bubblewrap'))));
      expect(box.calls, isEmpty);
    });

    test('an answer with the wrong shape is not taken', () {
      for (final json in [
        null,
        'x',
        {'format': 'deb'},
        {...Info('/x', Format.deb, 1).boxJson(), 'sha256': 'no'},
        {...Info('/x', Format.deb, 1).boxJson(), 'sha256': 'a' * 64, 'extra': {'exec': 'rm'}},
        {...Info('/x', Format.deb, 1).boxJson(), 'sha256': 'a' * 64, 'files': List.filled(6000, 'f')},
      ]) {
        expect(() => Info.fromBox('/x', 1, json), throwsA(isA<Refused>()));
      }
      final odd = Info.fromBox('/x', 1,
          {...Info('/x', Format.arch, 1).boxJson(), 'sha256': 'a' * 64, 'package': '--config=/x', 'name': 'a\u202eb'});
      expect([odd.package, odd.name, odd.installable], ['', 'a b', false]);
      expect(odd.refusal, contains('not a valid'));
    });

    test('what comes out of the box is checked again', () {
      final out = Directory('${box.dir}/out')..createSync();
      Link('${out.path}/l').createSync('../../etc');
      expect(() => checkOutput(out.path), throwsA(isA<Refused>()));
    });
  });

  group('the root helper', () {
    late String helper, fake, sha;
    late String package;

    setUp(() {
      fake = '${box.dir}/fake';
      for (final d in ['usr/bin', 'var/lib', 'var/tmp']) {
        Directory('$fake/$d').createSync(recursive: true);
      }
      File('$fake/usr/bin/pacman').writeAsStringSync('#!/bin/sh\n'
          'if [ "\$1" = -Qqp ]; then echo hello; exit 0; fi\n'
          'echo "\$*" >> $fake/log\n'
          'if [ "\$1" = -U ]; then /usr/bin/cat "\$4" >> $fake/installed; /usr/bin/ls "\${4%/*}" >> $fake/beside; '
          '/usr/bin/env | /usr/bin/sort >> $fake/env; fi\n');
      Process.runSync('chmod', ['755', '$fake/usr/bin/pacman']);
      Link('$fake/usr/bin/sha256sum').createSync('/usr/bin/sha256sum');
      helper = '${box.dir}/smelter-root';
      final r = Process.runSync('gcc', [
        '-Wall', '-Wextra', '-Werror', '-DSMELTER_TEST', '-DSMELTER_ROOT="$fake"', 'helper/smelter-root.c', '-o', helper,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      // pkexec stands aside: the same program, with the file as its input.
      File('$fake/usr/bin/pkexec').writeAsStringSync('#!/bin/sh\nshift\necho "\$*" >> $fake/asked\nexec $helper "\$@"\n');
      Process.runSync('chmod', ['755', '$fake/usr/bin/pkexec']);
      package = box.file('pkg', utf8.encode('the package'));
      sha = (Process.runSync('sha256sum', [package]).stdout as String).split(' ').first;
    });

    ProcessResult run(List<String> args) => Process.runSync(helper, args, environment: {'EVIL': '1'});
    String log() => File('$fake/log').existsSync() ? File('$fake/log').readAsStringSync() : '';

    test('installs its own copy, hash checked, with its own environment, and leaves nothing', () {
      File('$package.sig').writeAsStringSync('sig');
      final r = run(['send', 'hello', sha, package]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(log(), matches(RegExp('^-U --noconfirm -- $fake/var/lib/smelter/stage-\\w+/package.pkg.tar.zst\n\$')));
      expect(File('$fake/installed').readAsStringSync(), 'the package');
      expect(File('$fake/beside').readAsStringSync(), contains('package.pkg.tar.zst.sig'));
      expect(File('$fake/env').readAsStringSync(), isNot(contains('EVIL')));
      expect(Directory('$fake/var/lib/smelter').listSync(), isEmpty);
      expect(Directory('$fake/var/lib/smelter').statSync().mode & 511, 448);
      expect(Directory('$fake/var/tmp').listSync(), isEmpty);
      expect(File('$fake/asked').readAsStringSync(), 'install hello $sha\n', reason: 'no path for the prompt to show');
    });

    test('a swapped file, a link, another name and bad arguments are refused', () {
      File(package).writeAsStringSync('swapped');
      expect(run(['send', 'hello', sha, package]).stderr, contains('not the one'));
      File(package).writeAsStringSync('the package');
      Link('$package.link').createSync(package);
      expect(run(['send', 'hello', sha, '$package.link']).stderr, contains('cannot open'));
      expect(run(['send', 'harmless', sha, package]).stderr, contains('not called'));
      for (final args in [
        ['send', 'hello', 'x', package],
        ['send', 'hello', sha, 'relative'],
        ['send', 'hello', sha, '/dev/zero'],
        ['install', 'hello', sha, package],
        ['repo', '-Syu'],
        ['repo', 'a b'],
        ['remove', 'core/glibc'],
        ['remove', 'x;reboot'],
        ['remove', 'a', 'b'],
        ['-U', package],
      ]) {
        expect(run(args).exitCode, isNot(0), reason: '$args');
      }
      expect(log(), isEmpty);
      expect(Directory('$fake/var/lib/smelter').listSync(), isEmpty);
    });

    test('install reads only a file given to it as input', () {
      final r = run(['install', 'hello', sha]);
      expect([r.exitCode, '${r.stderr}'], [1, contains('standard input')]);
      expect(File('helper/smelter-root.c').readAsStringSync(), isNot(contains('open_as_user')));
    });

    test('a signature that is a link or unreadable stops it', () {
      Link('$package.sig').createSync('$package.nowhere');
      expect(run(['send', 'hello', sha, package]).stderr, contains('signature'));
      Link('$package.sig').deleteSync();
      File('$package.sig').writeAsStringSync('sig');
      Process.runSync('chmod', ['000', '$package.sig']);
      expect(run(['send', 'hello', sha, package]).stderr, contains('signature'));
      expect(log(), isEmpty);
    });

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue);
    }

    List<FileSystemEntity> stages() {
      final d = Directory('$fake/var/lib/smelter');
      return d.existsSync() ? d.listSync() : [];
    }

    void slow(String name, String body) {
      Link('$fake/usr/bin/$name').existsSync() ? Link('$fake/usr/bin/$name').deleteSync() : null;
      File('$fake/usr/bin/$name').writeAsStringSync('#!/bin/sh\n$body\n');
      Process.runSync('chmod', ['755', '$fake/usr/bin/$name']);
    }

    test('a signal before pacman runs leaves no copy behind', () async {
      slow('sha256sum', 'echo > $fake/hashing; /usr/bin/sleep 3; exec /usr/bin/sha256sum "\$@"');
      final p = await Process.start(helper, ['send', 'hello', sha, package]);
      await until(() => File('$fake/hashing').existsSync());
      expect(stages(), hasLength(1));
      p.kill(ProcessSignal.sigterm);
      expect(await p.exitCode, isNot(0));
      expect(stages(), isEmpty);
      expect(log(), isEmpty);
    });

    test('a signal while pacman works lets it finish', () async {
      slow('pacman', 'if [ "\$1" = -Qqp ]; then echo hello; exit 0; fi\necho > $fake/working; /usr/bin/sleep 2; echo finished >> $fake/log');
      final p = await Process.start(helper, ['send', 'hello', sha, package]);
      await until(() => File('$fake/working').existsSync());
      for (final s in [ProcessSignal.sigterm, ProcessSignal.sigint, ProcessSignal.sighup]) {
        p.kill(s);
      }
      expect(await p.exitCode, 0);
      expect(log(), 'finished\n');
      expect(stages(), isEmpty);
    });

    test('stages left over a day ago are swept, but not one in use', () async {
      for (final name in ['stage-old', 'stage-held', 'stage-new']) {
        Directory('$fake/var/lib/smelter/$name').createSync(recursive: true);
        File('$fake/var/lib/smelter/$name/package.pkg.tar.zst').writeAsStringSync('x');
      }
      Process.runSync('chmod', ['700', '$fake/var/lib/smelter']);
      for (final name in ['stage-old', 'stage-held']) {
        Process.runSync('touch', ['-d', '2 days ago', '$fake/var/lib/smelter/$name']);
      }
      final holder = await Process.start('flock', ['$fake/var/lib/smelter/stage-held', 'sh', '-c', 'echo held; exec sleep 20']);
      addTearDown(holder.kill);
      await holder.stdout.first;
      expect(run(['send', 'hello', sha, package]).exitCode, 0);
      expect(stages().map((e) => e.path.split('/').last).toSet(), {'stage-held', 'stage-new'});
    });

    test('repo and remove by name', () {
      expect(run(['repo', 'hello']).exitCode, 0);
      expect(run(['remove', 'gtk3']).exitCode, 0);
      expect(log(), '-S --needed --noconfirm -- hello\n-R --noconfirm -- gtk3\n');
    });

    test('without root the real one does nothing', () {
      final real = '${box.dir}/real';
      expect(Process.runSync('gcc', ['helper/smelter-root.c', '-o', real]).exitCode, 0);
      expect(Process.runSync(real, ['remove', 'hello']).stderr, contains('pkexec'));
    });

    test('the policy asks an administrator every time', () {
      final policy = File('data/org.forgeos.smelter.policy').readAsStringSync();
      expect(RegExp('>auth_admin<').allMatches(policy), hasLength(3));
      expect(policy, isNot(contains('_keep')));
      expect(policy, contains(helperPath));
    });
  });
}
