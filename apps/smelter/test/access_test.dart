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
  void close() {}
}

void main() {
  late Box box;
  late FakeBroker broker;
  setUpAll(buildCli);
  setUp(() {
    box = Box();
    broker = FakeBroker();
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
    expect(exec(m.id), 'env APPIMAGE_EXTRACT_AND_RUN=1 /usr/bin/touchstone run "${m.launch.single}" -- %F',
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

  test('removing takes the permissions back and, if asked, the box\'s files', () async {
    for (final deleteData in [false, true]) {
      final m = await engine().decide(await appimage(), full: false, give: {'network'});
      final home = Directory('${box.env.dataHome}/touchstone/homes/${m.boxes.single}')..createSync(recursive: true);
      File('${home.path}/saved').writeAsStringSync('x');
      final said = <String>[];
      await engine().remove(m.id, said.add, deleteData: deleteData);
      expect(broker.records[m.boxes.single]!.grants, isEmpty);
      expect(home.existsSync(), !deleteData);
      expect(said.any((l) => l.contains('were kept')), !deleteData);
      expect(File(engine().desktopFile(m.id)).existsSync(), isFalse);
      expect(Directory(engine().appDir(m.id)).existsSync(), isFalse);
    }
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
