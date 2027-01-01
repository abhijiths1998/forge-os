// Opening a new app: what is started how, what the broker is told, and what
// happens when it is not there. Nothing here reaches a real broker.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/inspect.dart';
import 'package:smelter/core/install.dart';
import 'package:smelter/core/touchstone.dart';

import 'fixtures.dart';

/// The broker's rules that Smelter leans on, in memory.
class FakeBroker implements Broker {
  final records = <String, BoxRecord>{};
  final asked = <String>[];
  bool down = false;
  final running = <String>{};
  String? homes;

  Future<Broker> connect(Env env) async => down ? throw Refused(brokerDown) : this;

  @override
  Future<Map<String, BoxRecord>> apps() async => Map.of(records);

  BoxRecord _of(String app) => records[app] ?? BoxRecord();

  @override
  Future<void> set(String app, String permission, String setting) async {
    asked.add('set $permission $setting');
    final r = _of(app);
    records[app] = BoxRecord(kind: r.kind, downloaded: r.downloaded, grants: {
      for (final e in r.grants.entries)
        if (e.key != permission) e.key: e.value,
      if (setting != 'ask') permission: setting,
    });
  }

  @override
  Future<void> setKind(String app, String kind, Uint8List? password) async {
    final given = password == null ? null : utf8.decode(password);
    password?.fillRange(0, password.length, 0);
    asked.add('kind $kind');
    final r = _of(app);
    // Nothing Smelter starts is a package manager's, so it always looks.
    if (kind == 'full' && given != 'correct horse') throw Refused(wrongPassword);
    records[app] = BoxRecord(kind: kind, downloaded: r.downloaded, grants: r.grants);
  }

  @override
  Future<String?> forget(String app) async {
    asked.add('forget $app');
    if (running.contains(app)) throw AppRunning();
    records.remove(app);
    final home = '$homes/$app';
    return Directory(home).existsSync() ? home : null;
  }

  @override
  void close() {}
}

void main() {
  late Box box;
  late FakeBroker broker;
  setUpAll(buildCli);
  setUp(() {
    box = Box();
    broker = FakeBroker()..homes = '${box.env.dataHome}/touchstone/homes';
  });
  tearDown(() => box.dispose());

  Engine engine() => Engine(box.env, connect: broker.connect);
  String entry(String id) => File(engine().desktopFile(id)).readAsStringSync();
  String exec(String id) => RegExp(r'^Exec=(.*)$', multiLine: true).firstMatch(entry(id))![1]!;
  Uint8List secret(String s) => Uint8List.fromList(utf8.encode(s));

  var images = 0;
  Future<Manifest> appimage() async =>
      engine().install(await inspect(await appImage(box, 'Hello${++images}.AppImage', helloRoot), box.env), (_) {});
  Future<Manifest> package() async => engine().install(await inspect(box.file('hello.deb', deb()), box.env), (_) {});

  /// The starts are detached: wait for the stand-in to have written.
  Future<List<String>> started() async {
    for (var i = 0; i < 100; i++) {
      final runs = box.calls.where((c) => c.startsWith('touchstone run ')).toList();
      if (runs.isNotEmpty) return runs;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return const [];
  }

  test('a new app is not started, and its menu entry asks first', () async {
    final m = await appimage();
    expect([m.access, exec(m.id)], ['', '/usr/bin/smelter --open ${m.id}']);
    expect(entry(m.id), contains('X-Smelter=1'));
    await expectLater(engine().open(m), throwsA(isA<Undecided>()));
    expect(broker.asked, isEmpty);
    expect(box.calls, isEmpty);
  });

  test('contained with nothing switched on tells the broker nothing, and runs through touchstone', () async {
    final m = await engine().decide(await appimage(), full: false);
    expect([m.access, broker.asked], ['contained', isEmpty]);
    expect(exec(m.id), 'env "APPIMAGE_EXTRACT_AND_RUN=1" /usr/bin/touchstone run "${m.launch.single}" -- %F',
        skip: m.env.isEmpty ? 'FUSE 2 is installed' : false);
    expect(exec(m.id), endsWith('/usr/bin/touchstone run "${m.launch.single}" -- %F'));
    await engine().open(m);
    expect(await started(), ['touchstone run ${m.launch.single} --']);
  });

  test('what was switched on is what is given', () async {
    final m = await engine().decide(await appimage(), full: false, give: {'network', 'files'}, folder: 'videos');
    expect(broker.asked, ['set network always', 'set files:videos always']);
    broker.asked.clear();
    await engine().decide(m, full: false, give: {'notifications'}, folder: 'videos');
    expect(broker.asked, ['set network ask', 'set notifications always', 'set files:videos ask']);
  });

  test('full access takes the password, wipes it, and writes it nowhere', () async {
    final m = await appimage();
    final wrong = secret('hunter2-not-it');
    await expectLater(engine().decide(m, full: true, password: wrong), throwsA(predicate((e) => '$e' == wrongPassword)));
    expect(wrong, everyElement(0));
    expect([engine().find(m.id)!.access, exec(m.id)], ['', '/usr/bin/smelter --open ${m.id}']);
    final right = secret('correct horse');
    final full = await engine().decide(m, full: true, password: right);
    expect(right, everyElement(0));
    expect(full.access, 'full');
    await engine().open(full);
    expect(await started(), hasLength(1));
    for (final f in Directory(box.dir).listSync(recursive: true).whereType<File>()) {
      final text = latin1.decode(f.readAsBytesSync());
      expect(text.contains('correct horse') || text.contains('hunter2'), isFalse, reason: f.path);
    }
  });

  test('contained once, full access still takes the password', () async {
    final m = await engine().decide(await appimage(), full: false, give: {'network'});
    await expectLater(engine().decide(m, full: true, password: secret('anything')),
        throwsA(predicate((e) => '$e' == wrongPassword)));
    expect([engine().find(m.id)!.access, broker.records[m.boxes.single]!.kind], ['contained', null]);
    expect((await engine().decide(m, full: true, password: secret('correct horse'))).access, 'full');
  });

  test('a package is boxed like an AppImage, and asks first', () async {
    final m = await package();
    expect([m.access, exec(m.id), m.about['wont'], m.name], ['', '/usr/bin/smelter --open ${m.id}', '', 'Hello']);
    expect(m.launch.first, startsWith('${engine().appDir(m.id)}/root/'));
    final boxed = await engine().decide(m, full: false);
    expect(boxed.boxes.single, startsWith('unpacked.'));
    expect(exec(m.id), '/usr/bin/touchstone run ${m.launch.first} -- --greet %U');
    await engine().open(boxed);
    expect(await started(), ['touchstone run ${m.launch.first} -- --greet']);
    final full = await engine().decide(boxed, full: true, password: secret('correct horse'));
    // Taken back in Temper, or the program changed since: ask again.
    broker.records[full.boxes.single] = BoxRecord(kind: 'contained', downloaded: true);
    await expectLater(engine().open(full), throwsA(isA<Undecided>()));
  });

  test('what an unpacked package will miss is noted for the sheet', () async {
    final data = [
      ...helloFiles(),
      T('./etc/hello.conf', data: 'x=1\n'),
      T('./var/lib/hello/state', data: 'x'),
      T('./usr/lib/x86_64-linux-gnu/libhello.so.1', data: 'x'),
    ];
    final m = await engine().install(await inspect(box.file('hello.deb', deb(data: data)), box.env), (_) {});
    expect(m.about['wont'], 'etc,var,multiarch');
    // From an earlier Smelter, which did not record it.
    _age(box, m);
    expect(engine().find(m.id)!.about['wont'], 'unknown,multiarch');
  });

  test('no broker: nothing is decided or started', () async {
    final m = await appimage();
    final full = await engine().decide(await package(), full: true, password: secret('correct horse'));
    broker.down = true;
    for (final go in [
      () => engine().ready(m),
      () => engine().decide(m, full: false),
      () => engine().decide(m, full: true, password: secret('correct horse')),
      () => engine().open(full),
    ]) {
      await expectLater(go(), throwsA(predicate((e) => '$e' == brokerDown)));
    }
    expect(engine().find(m.id)!.access, '');
    expect(await started(), isEmpty);
  });

  test('no Touchstone: nothing is started, and older entries are left working', () async {
    box.dispose();
    box = Box(touchstone: false);
    final m = await appimage();
    await expectLater(engine().ready(m), throwsA(predicate((e) => '$e' == touchstoneMissing)));
    _age(box, m);
    final before = entry(m.id);
    expect(engine().find(m.id)!.access, isNull);
    expect(entry(m.id), before);
  });

  test('an install from before Touchstone is moved over once, keeping its entry', () async {
    final m = await appimage();
    final other = await package();
    _age(box, m);
    _age(box, other);
    expect(engine().find(other.id)!.access, '');
    expect(exec(other.id), '/usr/bin/smelter --open ${other.id}');
    final moved = engine().find(m.id)!;
    expect([moved.access, exec(m.id)], ['', '/usr/bin/smelter --open ${m.id}']);
    expect(entry(m.id), allOf(contains('Name=Hello Image'), contains('Icon=${m.icon}'), contains('Categories=Utility;')));
    await engine().decide(engine().find(other.id)!, full: true, password: secret('correct horse'));
    expect(exec(other.id), '/usr/bin/touchstone run ${other.launch.first} -- --greet %U');
  });

  test('a record pointing outside its folder is not touched or started', () async {
    final m = await appimage();
    final json = File('${box.env.root}/manifests/${m.id}.json');
    final record = jsonDecode(json.readAsStringSync()) as Map<String, dynamic>..['launch'] = ['/usr/bin/true'];
    json.writeAsStringSync(jsonEncode(record));
    await expectLater(engine().decide(engine().find(m.id)!, full: false), throwsA(isA<Refused>()));
  });

  Directory boxHome(Manifest m) {
    final home = Directory('${broker.homes}/${m.boxes.single}')..createSync(recursive: true);
    File('${home.path}/saved').writeAsStringSync('x');
    return home;
  }

  Set<String> everything() => {
        for (final e in Directory(box.dir).listSync(recursive: true, followLinks: false))
          if (!e.path.startsWith(broker.homes!)) e.path,
      };

  test('removing forgets the app and leaves no trace, keeping its box folder unless asked', () async {
    for (final (deleteData, make) in [(false, appimage), (true, package)]) {
      final installed = await make();
      final m = await engine().decide(installed, full: false, give: {'network'});
      final home = boxHome(m);
      final other = Directory('${broker.homes}/file.other.h0123456789abcdef')..createSync();
      final left = <Leftover>[];
      await engine().remove(m.id, (_) {}, deleteData: deleteData, left: left.add);
      expect(broker.records, isEmpty);
      expect(home.existsSync(), !deleteData);
      expect(other.existsSync(), isTrue);
      expect([for (final l in left) l.path], deleteData ? isEmpty : [home.path]);
      // No menu entry, icon, unpacked folder or record.
      expect(everything().where((f) => f.contains(m.id)), isEmpty);
      if (!deleteData) {
        engine().deleteLeftover(left.single);
        expect([home.existsSync(), other.existsSync()], [false, true]);
      }
    }
    // The same file again is a first start.
    final again = await package();
    expect([again.access, exec(again.id)], ['', '/usr/bin/smelter --open ${again.id}']);
  });

  test('while it runs in its box, nothing is removed', () async {
    final m = await engine().decide(await appimage(), full: false);
    final home = boxHome(m);
    broker.running.add(m.boxes.single);
    final before = everything();
    await expectLater(engine().remove(m.id, (_) {}, deleteData: true),
        throwsA(predicate((e) => '$e' == 'Close ${m.name} first')));
    await expectLater(engine().trash(m, (_) {}), throwsA(isA<Refused>()));
    expect(everything(), before);
    expect(home.existsSync(), isTrue);
  });

  test('without the broker, or without Touchstone, it is removed and the permissions are said to stay', () async {
    for (final gone in ['broker', 'touchstone']) {
      final m = await engine().decide(await appimage(), full: false);
      final home = boxHome(m);
      if (gone == 'broker') {
        broker.down = true;
      } else {
        broker.down = true;
        File('${box.dir}/root/usr/bin/touchstone').deleteSync();
      }
      final said = <String>[];
      final left = <Leftover>[];
      await engine().remove(m.id, said.add, deleteData: true, left: left.add);
      expect(engine().find(m.id), isNull, reason: gone);
      expect(said.join(' '), allOf(contains('the permissions stayed'), contains(home.path)));
      expect([left, home.existsSync()], [isEmpty, true]);
      broker.down = false;
    }
  });

  test('only a real folder of this app, directly in the homes folder, is ever deleted', () async {
    final m = await engine().decide(await appimage(), full: false);
    final precious = Directory('${box.env.home}/precious')..createSync(recursive: true);
    File('${precious.path}/keep').writeAsStringSync('x');
    Directory(broker.homes!).createSync(recursive: true);
    Link('${broker.homes}/${m.boxes.single}').createSync(precious.path);
    final said = <String>[];
    final left = <Leftover>[];
    await engine().remove(m.id, said.add, deleteData: true, left: left.add);
    expect([left, File('${precious.path}/keep').existsSync()], [isEmpty, true]);
    expect(said.join(' '), contains('leaves that alone'));
    final app = m.boxes.single;
    for (final bad in [
      Leftover('x', app, '${broker.homes}/$app'),
      Leftover('x', app, precious.path),
      Leftover('x', app, '${broker.homes}/file.other.h0123456789abcdef'),
      Leftover('x', '..', '${broker.homes}/..'),
    ]) {
      expect(() => engine().deleteLeftover(bad), throwsA(isA<Refused>()));
    }
    expect(File('${precious.path}/keep').existsSync(), isTrue);
  });

  test('Move to trash removes it and trashes the download, unless it changed', () async {
    final path = await appImage(box, 'Hello.AppImage', helloRoot);
    for (final changed in [false, true]) {
      final m = await engine().install(await inspect(path, box.env), (_) {});
      if (changed) File(path).writeAsStringSync('something else', mode: FileMode.append);
      final said = await engine().trash(m, (_) {});
      expect(engine().list(), isEmpty);
      expect(File(path).existsSync(), changed);
      expect(said, contains(changed ? 'has changed' : 'is in the trash'));
      if (!changed) {
        final trash = '${box.env.dataHome}/Trash';
        expect(File('$trash/info/Hello.AppImage.trashinfo').readAsStringSync(), contains('Path=$path\n'));
        File('$trash/files/Hello.AppImage').renameSync(path);
      }
    }
  });

  final real = File('../../de/target/debug/touchstone');
  test('the real touchstone boxes what was unpacked, with no broker', () async {
    box.dispose();
    box = Box(touchstone: false);
    Link('${box.dir}/root/usr/bin/touchstone').createSync(real.resolveSymbolicLinksSync());
    final run = Directory('${box.dir}/run')..createSync();
    Process.runSync('chmod', ['700', run.path]);
    final data = [
      for (final f in helloFiles())
        if (f.name != './opt/hello/hello') f,
      T.exe('./opt/hello/hello', '#!/bin/sh\necho "args \$*"\necho "at \$0"\nls "\$HOME"\ncat "\$HOME/secret"\n'),
    ];
    final m = await engine().install(await inspect(box.file('hello.deb', deb(data: data)), box.env), (_) {});
    File('${box.env.home}/secret').writeAsStringSync('the secret');
    final env = {'HOME': box.env.home, 'PATH': '/usr/bin', 'XDG_RUNTIME_DIR': run.path};
    Future<ProcessResult> ts(List<String> args) => Process.run(real.absolute.path, args, environment: env, includeParentEnvironment: false);
    final id = (await ts(['id', m.launch.first])).stdout.toString().trim();
    expect(id, matches(boxIdPattern));
    expect(id, startsWith('unpacked.'));
    final r = await ts(['run', m.launch.first, '--', ...m.launch.skip(1)]);
    expect(r.stdout, 'args --greet\nat /opt/hello/hello\n', reason: '${r.stderr}');
    expect(r.stderr, contains('secret: No such file'));
    // A changed program is a different app, which has been allowed nothing.
    File(m.launch.first).writeAsStringSync('# changed\n', mode: FileMode.append);
    expect((await ts(['id', m.launch.first])).stdout.toString().trim(), isNot(id));
  }, skip: real.existsSync() ? false : 'build de/crates/touchstone first', timeout: const Timeout(Duration(minutes: 2)));

  // Who may ask the broker what goes by the program's path, so both are laid
  // where they are installed, over a /usr that only this test sees. Nothing
  // here is ever given a password.
  List<String> overlay(String ours) =>
      ['--dev-bind', '/', '/', '--overlay-src', '/usr', '--overlay-src', ours, '--ro-overlay', '/usr'];
  final probe = Directory.systemTemp.createTempSync('overlay');
  // Touchstone's box lays a second one over it, and Linux stacks only two: none
  // are left where / is an overlay already, as in a container.
  final canOverlay = Process.runSync('bwrap', [...overlay(probe.path), 'bwrap', ...overlay(probe.path), 'true']).exitCode == 0;
  probe.deleteSync();
  test('the real broker forgets a removed app, and nothing is removed while it runs', () async {
    box.dispose();
    box = Box(touchstone: false);
    broker.homes = '${box.env.dataHome}/touchstone/homes';
    Link('${box.dir}/root/usr/bin/touchstone').createSync(real.resolveSymbolicLinksSync());
    final data = [
      for (final f in helloFiles())
        if (f.name != './opt/hello/hello') f,
      T.exe('./opt/hello/hello', '#!/bin/sh\necho x > "\$HOME/saved"\necho started\nexec sleep 60\n'),
    ];
    var m = await engine().install(await inspect(box.file('hello.deb', deb(data: data)), box.env), (_) {});
    // `touchstone id` wants a runtime folder to exist, not a broker in it.
    box.env.vars['XDG_RUNTIME_DIR'] = (Directory('${box.dir}/run')..createSync()).path;
    m = await engine().decide(m, full: false);
    final usr = '${box.dir}/usr';
    for (final (from, to) in [(real.path, 'bin/touchstone'), (cliPath, 'lib/smelter/smelter')]) {
      File('$usr/$to').parent.createSync(recursive: true);
      File(from).copySync('$usr/$to');
    }
    final script = File('${box.dir}/real.sh')..writeAsStringSync(r'''
set -u
program=$1 id=$2 app=$3 out=$4
export XDG_RUNTIME_DIR=/run/t
mkdir -m 700 /run/t
/usr/bin/touchstone broker 2>"$out/broker" &
for i in $(seq 100); do [ -S /run/t/touchstone.sock ] && break; sleep 0.1; done
/usr/bin/touchstone run "$program" >"$out/app" 2>&1 &
run=$!
for i in $(seq 100); do grep -q started "$out/app" && break; sleep 0.1; done
/usr/lib/smelter/smelter remove "$id" --delete-data >"$out/running" 2>&1
echo $? >>"$out/running"
ls "$XDG_DATA_HOME/smelter/apps/$id" "$XDG_DATA_HOME/touchstone/homes/$app" >"$out/kept" 2>&1
kill $run
wait $run
sleep 1
/usr/lib/smelter/smelter remove "$id" --delete-data >"$out/stopped" 2>&1
echo $? >>"$out/stopped"
''');
    final r = await Process.run(
        'bwrap',
        [
          ...overlay(usr),
          '--tmpfs', '/run', '--proc', '/proc', '--unshare-pid', '--die-with-parent', //
          'bash', script.path, m.launch.first, m.id,
          m.boxes.single, box.dir,
        ],
        environment: {'HOME': box.env.home, 'XDG_DATA_HOME': box.env.dataHome, 'PATH': '/usr/bin'},
        includeParentEnvironment: false);
    String out(String name) => File('${box.dir}/$name').readAsStringSync();
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(out('app'), contains('started'), reason: out('broker'));
    expect(out('running'), allOf(contains('Close Hello first'), isNot(endsWith('\n0\n'))));
    expect(out('kept'), allOf(contains('root'), contains('saved')));
    expect(out('stopped'), allOf(contains('Removed'), isNot(contains('Note:')), endsWith('\n0\n')));
    expect(engine().list(), isEmpty);
    expect(Directory(engine().appDir(m.id)).existsSync(), isFalse);
    expect(Directory('${broker.homes}/${m.boxes.single}').existsSync(), isFalse);
  },
      skip: !real.existsSync()
          ? 'build de/crates/touchstone first'
          : (canOverlay ? false : 'bwrap cannot lay an overlay here'),
      timeout: const Timeout(Duration(minutes: 2)));

  test('what is sent to the broker is the MessagePack it reads', () {
    expect(pack('Apps'), [0xa4, ...'Apps'.codeUnits]);
    expect(pack({'t': const U64(-2)}), [0x81, 0xa1, 0x74, 0xcf, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe]);
    expect(pack(Uint8List.fromList([1, 200])), [0x92, 0x01, 0xcc, 200]);
    final long = {'password': Uint8List(300), 'x': 'y' * 40, 'n': null, 'b': true};
    expect(unpack(pack(long)), long);
    expect(() => unpack(Uint8List.fromList([0xda, 0xff, 0xff])), throwsFormatException);
    expect(() => unpack(Uint8List.fromList(List.filled(40, 0x91))), throwsFormatException);
  });
}

/// Makes [m] look as installs did before Touchstone: started directly.
void _age(Box box, Manifest m) {
  final json = File('${box.env.root}/manifests/${m.id}.json');
  final record = jsonDecode(json.readAsStringSync()) as Map<String, dynamic>
    ..remove('access')
    ..remove('about')
    ..remove('boxes');
  json.writeAsStringSync(jsonEncode(record));
  final entry = File('${box.env.dataHome}/applications/smelter-${m.id}.desktop');
  final field = m.format == 'appimage' ? '%F' : '%U';
  entry.writeAsStringSync(entry
      .readAsStringSync()
      .replaceFirst('X-Smelter=1\n', '')
      .replaceFirst(RegExp(r'^Exec=.*$', multiLine: true), 'Exec=${m.launch.map((a) => '"$a"').join(' ')} $field'));
}
