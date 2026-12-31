import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smelter/core/archive.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/box.dart';
import 'package:smelter/core/cli.dart';
import 'package:smelter/core/desktop.dart';
import 'package:smelter/core/inspect.dart';
import 'package:smelter/core/install.dart';

import 'fixtures.dart';

void main() {
  late Box box;
  setUpAll(buildCli);
  setUp(() => box = Box());
  tearDown(() => box.dispose());

  Future<Info> look(String name, List<int> bytes) => inspect(box.file(name, bytes), box.env);
  void quiet(String _) {}

  /// Installs, checks, removes, and expects the home as it was.
  Future<void> cycle(Info info, Future<void> Function(Engine, Manifest) check, {String choice = 'install'}) async {
    expect(info.refusal, '');
    final engine = Engine(box.env);
    final m = await engine.install(info, quiet, choice: choice);
    expect(engine.list().single.id, m.id);
    await check(engine, m);
    await engine.remove(m.id, quiet, deleteData: true);
    expect(engine.list(), isEmpty);
    expect(Directory(engine.appDir(m.id)).existsSync(), isFalse);
    expect(File(engine.desktopFile(m.id)).existsSync(), isFalse);
    expect(box.homeFiles.where((f) => FileSystemEntity.isFileSync('${box.dir}/home/$f') && f.startsWith('.local') && !f.contains('flatpak/appstream')), isEmpty);
  }

  void valid(String desktopFile) {
    final r = Process.runSync('desktop-file-validate', [desktopFile]);
    expect(r.exitCode, 0, reason: '${r.stdout}${File(desktopFile).readAsStringSync()}');
  }

  group('a reader that gave no answer', () {
    String why(int code, [String err = '']) => readerFailed(BoxResult(code, Uint8List(0), err)).reason;

    test('blames the computer, the sandbox or the file only as far as it can tell', () {
      expect(why(137), stoppedEarly);
      expect(why(-9), stoppedEarly);
      expect(why(134, 'Could not start thread: 11 (Resource temporarily unavailable)'), shortOfResources);
      expect(why(255, 'ProcessException: Cannot allocate memory'), shortOfResources);
      expect(why(1, 'bwrap: Creating new namespace failed: Resource temporarily unavailable'), shortOfResources);
      expect(why(1, 'bwrap: No permissions to create new namespace'), contains('sandbox could not be started'));
      expect(why(125, 'smelter-box: dup: Bad file descriptor'), contains('sandbox could not be started'));
      expect(why(152), contains('processor time'));
      for (final code in [0, 1, 139, 255]) {
        expect(why(code), contains('damaged'));
      }
    });

    test('keeps the exit and the last words for diagnosis, made safe, out of the reason', () {
      final f = readerFailed(BoxResult(139, Uint8List(0), '${'x' * 2000}\n\x1b[31mlast \u202ewords'));
      expect(f.detail, startsWith('signal 11, 0 bytes of answer, stderr: '));
      expect(f.detail, endsWith('[31mlast words'));
      expect(f.detail.length, lessThan(700));
      expect(f.detail, isNot(matches(RegExp(r'[\x00-\x1f\u202e]'))));
      expect(f.reason, isNot(contains('words')));
    });

    test('a box short of threads or memory does not call a good AppImage damaged', () async {
      final path = await appImage(box, 'Hello.AppImage', helloRoot);
      for (final limits in const [BoxLimits(tasks: 10), BoxLimits(memory: 32 << 20)]) {
        final work = box.env.stage();
        final r = await runBox(
            box.env,
            ['/smelter-cli', 'boxed', 'analyse', jsonEncode({'name': 'Hello.AppImage', 'libDirs': <String>[], 'maxTotal': 1 << 30,
              'maxFiles': 1000, 'maxRatio': 200, 'ratioFloor': 64 << 20, 'seconds': 300, 'more': <String>[]})],
            file: path,
            work: work.path,
            limits: limits);
        final said = r.code == 0 ? utf8.decode(r.out) : readerFailed(r).reason;
        expect(said, contains('short of memory'), reason: '${r.code} ${r.err}');
        expect(said, isNot(contains('is damaged:')));
        work.deleteSync(recursive: true);
      }
    });
  });

  group('AppImage', () {
    test('reads name, version and icon, installs, launches and removes', () async {
      final path = await appImage(box, 'Hello.AppImage', helloRoot);
      final info = await inspect(path, box.env);
      expect([info.format, info.name, info.version], [Format.appimage, 'Hello Image', '4.5']);
      expect(info.icon, png);
      expect(info.signature, 'Not signed.');
      await cycle(info, (engine, m) async {
        expect(m.launch, ['${engine.appDir(m.id)}/Hello Image.AppImage']);
        expect(File(m.launch.single).statSync().mode & 511, 493);
        expect(File('${engine.appDir(m.id)}/icon.png').readAsBytesSync(), png);
        valid(engine.desktopFile(m.id));
        // Installing again updates in place.
        await engine.install(info, quiet);
        expect(engine.list(), hasLength(1));
        expect(Directory('${engine.appDir(m.id)}.old').existsSync(), isFalse);
      });
      expect(box.calls, isEmpty);
    });

    test('a hostile desktop entry adds no lines or commands', () async {
      final path = await appImage(
          box,
          'evil.AppImage',
          (r) => helloRoot(r,
              desktop: '[Desktop Entry]\nName=Evil\\nExec=rm -rf ~ \u202egpj.exe\nExec=sh -c "rm -rf ~"\n'
                  'Categories=Utility;\$(id);\nComment=a\\\\b\n'));
      final info = await inspect(path, box.env);
      expect(info.name, 'Evil Exec=rm -rf ~ gpj.exe');
      final m = await Engine(box.env).install(info, quiet);
      final text = File(Engine(box.env).desktopFile(m.id)).readAsStringSync();
      expect(RegExp(r'^Exec=', multiLine: true).allMatches(text), hasLength(1));
      expect(text, isNot(contains('sh -c')));
      expect(text, isNot(contains(r'$(id)')));
      valid(Engine(box.env).desktopFile(m.id));
    });

    test('a link out of the image is not followed', () async {
      final secret = box.file('secret', utf8.encode('[Desktop Entry]\nName=LEAK\n'));
      final path = await appImage(box, 'leak.AppImage', (r) => Link('$r/a.desktop').createSync(secret));
      final info = await inspect(path, box.env);
      expect(info.name, 'leak');
    });

    test('broken: no file system, or a damaged one', () async {
      final elf = File('/usr/bin/true').readAsBytesSync()..setAll(8, [0x41, 0x49, 2]);
      expect((await look('a.AppImage', elf)).refusal, contains('damaged'));
      expect((await look('b.AppImage', [...elf, ...ascii.encode('hsqs'), ...List.filled(200, 7)])).refusal, contains('damaged'));
      expect((await look('c.AppImage', File('/usr/bin/true').readAsBytesSync())).format, Format.unknown);
    });
  });

  group('Flatpak', () {
    test('a real bundle: installs per user and removes', () async {
      final info = await inspect(File('test/fixtures/hello.flatpak').absolute.path, box.env);
      expect([info.format, info.package, info.version], [Format.flatpak, 'org.example.Hello', 'master']);
      await cycle(info, (engine, m) async {
        expect(box.calls, contains(startsWith('flatpak install --user --noninteractive -y --bundle -- /')));
        expect(m.launch, ['flatpak', 'run', '--user', 'org.example.Hello']);
      });
      expect(box.calls, contains('flatpak uninstall --user --noninteractive -y --delete-data -- org.example.Hello'));
    });

    test('a reference file; one already installed is not ours to remove', () async {
      File('${box.dir}/home/flatpaks').writeAsStringSync('org.example.Hello\n');
      final info = await look('x.flatpakref',
          utf8.encode('[Flatpak Ref]\nName=org.example.Hello\nTitle=Hello\nUrl=https://example.org/repo\nBranch=stable\n'));
      expect([info.format, info.name], [Format.flatpakref, 'Hello']);
      final m = await Engine(box.env).install(info, quiet);
      expect(m.removable, isFalse);
      await expectLater(Engine(box.env).remove(m.id, quiet), throwsA(isA<Refused>()));
    });

    test('refuses option-like names and plain http', () async {
      for (final body in ['Name=--system\nUrl=https://x.org', 'Name=org.a.B\nUrl=http://x.org']) {
        expect((await look('x.flatpakref', utf8.encode('[Flatpak Ref]\n$body\n'))).installable, isFalse);
      }
    });
  });

  group('Arch package', () {
    test('shows files and script, installs and removes through pkexec', () async {
      final info = await look('hello-1.0-1-any.pkg.tar.zst', archPkg(box, 'hello'));
      expect([info.format, info.name, info.version], [Format.arch, 'hello', '1.0-1']);
      expect(info.files, ['/usr/bin/hello']);
      expect(info.script, contains('post_install'));
      expect(box.calls.where((c) => c.startsWith('pkexec')), isEmpty, reason: 'looking installs nothing');
      await cycle(info, (engine, m) async {});
      final run = box.calls.where((c) => c.startsWith('pkexec')).toList();
      // The path goes to the unprivileged half only: never onto the command line the prompt shows.
      expect(box.calls, contains('smelter-root send hello ${info.sha256} ${info.path}'));
      expect(run.first, 'pkexec /usr/lib/smelter/smelter-root install hello ${info.sha256}');
      expect(run.last, 'pkexec /usr/lib/smelter/smelter-root remove hello');
    });

    test('a closed password prompt installs nothing', () async {
      File('${box.dir}/home/deny').writeAsStringSync('');
      final info = await look('a.pkg.tar.zst', archPkg(box, 'hello'));
      await expectLater(Engine(box.env).install(info, quiet),
          throwsA(predicate((e) => '$e'.contains('password prompt was closed'))));
      expect(Engine(box.env).list(), isEmpty);
    });

    test('replacing an installed package offers no Remove', () async {
      final info = await look('a.pkg.tar.zst', archPkg(box, 'oldpkg'));
      expect(info.choices.single.label, 'Replace');
      expect((await Engine(box.env).install(info, quiet)).removable, isFalse);
    });

    test('traversal is refused; a plain archive is not a package', () async {
      final info = await look('a.pkg.tar.zst', archPkg(box, 'bad', more: [T('../../etc/passwd', data: 'x')]));
      expect(info.refusal, contains('outside'));
      expect((await look('b.tar.gz', gzip.encode(tar([T('a', data: 'b')])))).refusal, contains('not a package'));
    });

    test('a file swapped after it was looked at keeps the old hash for the root helper', () async {
      final path = box.file('a.pkg.tar.zst', archPkg(box, 'hello'));
      final info = await inspect(path, box.env);
      File(path).writeAsBytesSync(archPkg(box, 'other'));
      await Engine(box.env).install(info, quiet);
      expect(box.calls.lastWhere((c) => c.startsWith('pkexec')), endsWith(' hello ${info.sha256}'));
    });
  });

  group('Debian', () {
    test('offers the repositories and Flathub first, and unpacks without scripts', () async {
      final info = await look('hello.deb', deb(postinst: '#!/bin/sh\ntouch "\$HOME/RAN"\n'));
      expect([info.format, info.name, info.package], [Format.deb, 'Hello', 'hello']);
      expect(info.alternatives.map((a) => '${a.kind} ${a.name}'), ['repo hello', 'flatpak org.example.Hello']);
      expect(info.icon, png);
      await cycle(info, (engine, m) async {
        final root = '${engine.appDir(m.id)}/root';
        expect(File('$root/opt/hello/hello').statSync().mode & 511, 493);
        expect(Link('$root/usr/bin/hello').targetSync(), '../../opt/hello/hello');
        expect(m.launch, ['$root/opt/hello/hello', '--greet']);
        valid(engine.desktopFile(m.id));
        final r = Process.runSync(m.launch.first, m.launch.sublist(1));
        expect(r.stdout, 'hello --greet\n');
      });
      expect(File('${box.dir}/home/RAN').existsSync(), isFalse);
      expect(box.calls.where((c) => c.startsWith('pkexec')), isEmpty);
    });

    test('the alternative from the repositories', () async {
      final info = await look('hello.deb', deb());
      final m = await Engine(box.env).installAlternative(info, info.alternatives.first, quiet);
      expect(box.calls, contains('pkexec /usr/lib/smelter/smelter-root repo hello'));
      expect(m.removable, isTrue);
    });

    test('asks the AUR by exact name only', () async {
      Uri? asked;
      final found = await askAur('Hello', (u) async {
        asked = u;
        return '{"results":[{"Name":"hello-bin","Version":"1"},{"Name":"hello-evil","Version":"9"}]}';
      });
      expect(found.map((a) => a.name), ['hello-bin']);
      expect(asked!.host, 'aur.archlinux.org');
      expect(asked!.queryParametersAll['arg[]'], ['hello', 'hello-bin']);
    });

    final hostile = <String, (List<T>, String)>{
      'traversal': ([T('./opt/../../../evil', data: 'x')], 'outside its own folder'),
      'absolute path': ([T('/etc/evil', data: 'x')], 'absolute path'),
      'symlink escape': ([T.link('opt/x', '../../../../etc')], 'leading outside'),
      'chained symlink escape': (
        [T.link('opt/a', '.'), T.link('opt/b', 'a/a/../../../..')],
        'leading outside'
      ),
      'writing through a link': ([T.link('opt/a', '..'), T('opt/a/evil', data: 'x')], 'not a folder'),
      'hard link out': ([T('opt/x', type: '1', link: '../../etc/passwd')], 'outside'),
      'device file': ([T('opt/dev', type: '3')], 'device file'),
      'setuid': ([T('opt/root', data: 'x', mode: 2541)], 'setuid'),
      'system service': ([T('lib/systemd/system/x.service', data: 'x')], 'system services'),
      'kernel module': ([T('usr/lib/modules/x.ko', data: 'x')], 'kernel modules'),
      'nothing to run': ([T('usr/share/doc/x', data: 'x')], 'which program'),
      'twice': ([T('opt/x', data: 'a'), T('./opt/x', data: 'b')], 'twice'),
      'script tied to /opt': (
        [T.exe('usr/bin/hello', '#!/bin/sh\nexec /opt/elsewhere/run\n')],
        'system-wide'
      ),
    };
    hostile.forEach((what, c) {
      test('refuses $what', () async {
        final info = await look('bad.deb', deb(data: c.$1));
        expect(info.refusal, contains(c.$2));
        expect(info.installable, isFalse);
        await expectLater(Engine(box.env).install(info, quiet), throwsA(isA<Refused>()));
        expect(File('${box.dir}/evil').existsSync(), isFalse);
        expect(box.homeFiles.where((f) => f.endsWith('evil')), isEmpty);
      });
    });

    test('refuses a program whose libraries are missing', () async {
      // The system's own ld knows these; an empty library folder has none.
      final info = await inspect(
          box.file('x.deb', deb(data: [T('usr/bin/hello', bytes: File('/usr/bin/cat').readAsBytesSync(), mode: 493)])),
          box.envWith(libDirs: ['${box.dir}/nolib']));
      expect(info.refusal, contains('libc.so.6'));
    });

    test('a decompression bomb and too many files stop early', () async {
      final small = box.envWith(limits: const Limits(maxTotal: 1 << 20, ratioFloor: 1 << 16, maxFiles: 5));
      final bomb = box.file('bomb.deb', deb(data: [T('opt/zeros', bytes: List.filled(8 << 20, 0))]));
      expect((await inspect(bomb, small)).refusal, anyOf(contains('more than'), contains('bomb')));
      final many = box.file('many.deb', deb(data: [for (var i = 0; i < 9; i++) T('opt/$i', data: 'x')]));
      expect((await inspect(many, small)).refusal, contains('more than 5 files'));
      expect(Directory('${box.dir}/home/.cache/smelter').listSync(), isEmpty, reason: 'nothing left behind');
    });

    test('broken files and lying names', () async {
      final good = deb();
      expect((await look('cut.deb', good.sublist(0, good.length - 40))).refusal, contains('damaged'));
      expect((await look('junk.deb', deb(rawData: gzip.encode(List.filled(1024, 65))))).refusal, contains('broken header'));
      expect((await look('junk2.deb', deb(rawData: [0x1f, 0x8b, 1, 2, 3]))).refusal, contains('damaged'));
      expect((await look('text.deb', utf8.encode('hello there, not a package'))).format, Format.unknown);
      expect((await look('photo.jpg', good)).format, Format.deb);
    });

    test('a file name that looks like an option is only a file name', () async {
      final info = await look('-rf --system.deb', deb());
      await Engine(box.env).install(info, quiet);
      final other = await look('--help "%f".pkg.tar.zst', archPkg(box, 'hello'));
      await Engine(box.env).install(other, quiet);
      expect(box.calls.lastWhere((c) => c.startsWith('smelter-root')), endsWith(' ${other.path}'), reason: 'one argument, as it is');
    });
  });

  group('RPM', () {
    test('unpacks a self-contained one', () async {
      final info = await look(
          'hello.rpm',
          rpm(box, 'hello', (r) {
            Directory('$r/usr/bin').createSync(recursive: true);
            File('$r/usr/bin/hello').writeAsStringSync('#!/bin/sh\necho rpm\n');
            Process.runSync('chmod', ['755', '$r/usr/bin/hello']);
          }));
      expect([info.format, info.name, info.version], [Format.rpm, 'hello', '2.0-1']);
      await cycle(info, (engine, m) async => expect(Process.runSync(m.launch.first, []).stdout, 'rpm\n'));
    });

    test('refuses setuid, and a damaged header', () async {
      final bytes = rpm(box, 'su', (r) => File('$r/x').writeAsStringSync('x'), extra: {1030: [0x89ed]});
      expect((await look('su.rpm', bytes)).refusal, contains('setuid'));
      expect((await look('cut.rpm', bytes.sublist(0, 100))).refusal, contains('damaged'));
    });
  });

  group('Windows', () {
    test('runs an installer in its own prefix, keeps saves on remove', () async {
      final info = await look('setup.exe', exe());
      expect(info.format, Format.exe);
      expect(info.warnings.join(), contains('can read and change your files'));
      final engine = Engine(box.env);
      final m = await engine.install(info, quiet);
      expect(m.launch.last, endsWith('Demo/demo.exe'));
      expect(m.env['WINEPREFIX'], '${engine.appDir(m.id)}/prefix');
      valid(engine.desktopFile(m.id));
      await engine.remove(m.id, quiet);
      expect(Directory(engine.appDir(m.id)).existsSync(), isFalse);
      expect(box.homeFiles.where((f) => f.endsWith('me/save.dat')).single, contains('smelter/kept/'));
    });

    test('a portable program and an msi', () async {
      final engine = Engine(box.env);
      final portable = await engine.install(await look('tool.exe', exe()), quiet, choice: 'portable');
      expect(File(portable.launch.last).existsSync(), isTrue);
      final info = await look('pkg.msi', msi());
      expect(info.format, Format.msi);
      expect((await engine.install(info, quiet)).launch.last, endsWith('demo.exe'));
    });

    test('an installer that adds nothing leaves nothing', () async {
      File('${box.dir}/home/no-program').writeAsStringSync('');
      final info = await look('setup.exe', exe());
      await expectLater(Engine(box.env).install(info, quiet), throwsA(isA<Refused>()));
      expect(Directory(Engine(box.env).appDir(info.id)).existsSync(), isFalse);
    });

    test('without Wine, and not every OLE file is an installer', () async {
      expect((await look('doc.msi', msi(installer: false))).format, Format.unknown);
      final bare = Box(wine: false);
      addTearDown(bare.dispose);
      final info = await inspect(bare.file('a.exe', exe()), bare.env);
      expect(info.refusal, contains('needs Wine'));
      // Without pamac there is nothing to offer.
      expect(info.needs, isEmpty);
    });

    test('without Wine it can be installed, with the password asked by pamac', () async {
      final bare = Box(wine: false);
      addTearDown(bare.dispose);
      bare.stub('pamac', r': > "$HOME/installed"');
      bare.stub('pacman', r'[ "$1" = -Q ] && [ -e "$HOME/installed" ] || exit 1', system: true);
      final info = await inspect(bare.file('a.exe', exe()), bare.env);
      expect(info.needs, 'wine-staging');
      expect(info.refusal, isNot(contains('wine package')));
      await Engine(bare.env).installTool(info.needs, quiet);
      expect(bare.calls, contains('pamac install wine-staging --no-confirm'));
    });

    test('a refused password and no internet are said plainly', () async {
      final bare = Box(wine: false);
      addTearDown(bare.dispose);
      for (final (said, told) in [
        ('Error: Authorization failed', 'password was not given'),
        ('error: failed retrieving file core.db: Could not resolve host', 'Check the internet connection'),
      ]) {
        bare.stub('pamac', 'echo "$said"; exit 1');
        await expectLater(Engine(bare.env).installTool('wine-staging', quiet),
            throwsA(isA<Refused>().having((e) => e.reason, 'reason', contains(told))));
      }
    });
  });

  group('Android', () {
    Uint8List apk() => zip({'AndroidManifest.xml': androidManifest('org.example.game', '7.1'), 'classes.dex': [1, 2]});

    test('reads the manifest, hands over to Waydroid', () async {
      final info = await look('game.apk', apk());
      expect([info.format, info.package, info.version], [Format.apk, 'org.example.game', '7.1']);
      await cycle(info, (engine, m) async => expect(box.calls, contains(startsWith('waydroid app install -- /'))));
      expect(box.calls.last, 'waydroid app remove -- org.example.game');
    });

    test('without Waydroid it says what is needed', () async {
      final bare = Box(waydroid: false);
      addTearDown(bare.dispose);
      expect((await inspect(bare.file('a.apk', apk()), bare.env)).refusal, contains('waydroid init'));
    });

    test('a zip bomb is refused', () async {
      final small = box.envWith(limits: const Limits(ratioFloor: 1 << 20));
      final path = box.file('b.apk', zip({'AndroidManifest.xml': androidManifest('a.b', '1'), 'z': List.filled(4 << 20, 0)}));
      expect((await inspect(path, small)).refusal, contains('bomb'));
      expect((await look('c.apk', apk().sublist(0, 60))).installable, isFalse);
      expect((await look('d.apk', zip({'readme': [1]}))).format, Format.unknown);
    });
  });

  test('macOS files are refused plainly', () async {
    final dmg = [...List.filled(600, 1), ...ascii.encode('koly'), ...List.filled(508, 0)];
    for (final (name, bytes) in [('a.dmg', dmg), ('a.pkg', [...ascii.encode('xar!'), ...List.filled(64, 0)])]) {
      final info = await look(name, bytes);
      expect(info.refusal, contains('cannot run on this computer'));
    }
  });

  test('a tampered record cannot delete anything of yours', () async {
    final mine = File('${box.dir}/home/mine')..writeAsStringSync('keep');
    final engine = Engine(box.env);
    final m = await engine.install(await look('a.deb', deb()), quiet);
    final record = File('${box.env.root}/manifests/${m.id}.json');
    record.writeAsStringSync(jsonEncode({...m.toJson(), 'files': [mine.path, engine.desktopFile(m.id)]}));
    await engine.remove(m.id, quiet);
    expect(mine.existsSync(), isTrue);
    await expectLater(engine.remove('../..', quiet), throwsA(isA<Refused>()));
  });

  test('Exec arguments survive quoting', () {
    for (final a in ['/a b/c', r'x"$`\y', '100%', "it's"]) {
      final line = parseDesktop('[Desktop Entry]\nExec=${execArg(a)}\n')['Exec']!;
      expect(splitExec(line).single.replaceAll('%%', '%'), a);
    }
  });

  test('paths', () {
    expect(safePath('./usr//bin/x'), 'usr/bin/x');
    expect(() => safePath('a/../../b'), throwsA(isA<Refused>()));
  });

  test('the command line: inspect, list, remove', () async {
    final out = StringBuffer(), err = StringBuffer();
    Future<int> run(List<String> a) => cli(a, box.env, out: out, err: err);
    final path = box.file('a.deb', deb());
    expect(await run(['inspect', path, '--json']), 0);
    expect((jsonDecode('$out') as Map)['package'], 'hello');
    await Engine(box.env).install(await inspect(path, box.env), quiet);
    out.clear();
    expect(await run(['list', '--json']), 0);
    final id = ((jsonDecode('$out') as List).single as Map)['id'] as String;
    expect(await run(['remove', id]), 0);
    expect(await run(['remove', id]), 1);
    expect(await run(['nonsense']), 2);
  });
}
