import 'dart:io';

import 'package:diecast/core/browser.dart';
import 'package:diecast/core/desktop.dart';
import 'package:diecast/core/store.dart';
import 'package:diecast/core/urls.dart';
import 'package:flutter_test/flutter_test.dart';

const brave = Browser('Brave', '/usr/bin/brave', 'brave');
final url = normaliseUrl('https://chat.example.com/app/');
final refused = throwsA(isA<Refused>());

void main() {
  late Directory temp;
  late Store store;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('diecast-test');
    store = Store({'HOME': temp.path, 'PATH': ''});
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('app ids, as Brave 158 named them', () {
    const cases = {
      'http://localhost:47613/app/x': 'brave-localhost__app_x-Default',
      'http://127.0.0.1:47613/': 'brave-127.0.0.1__-Default',
      'http://localhost:47613/A/b/?q=1#f': 'brave-localhost__A_b_-Default',
      'http://localhost:47613/a.b-c_d;e=f/g:h@i': 'brave-localhost__a.b-c_d;e=f_g_h@i-Default',
      'http://localhost:47613//double//slash/': 'brave-localhost___double__slash_-Default',
      'http://localhost:47613/a/../b/./c': 'brave-localhost__b_c-Default',
    };
    cases.forEach((u, id) => expect(appId(brave, normaliseUrl(u), 'Default'), id, reason: u));
  });

  test('browser arguments', () {
    final own = browserArguments(url, id: 'chat', dataDir: '/d/chat', env: {'XDG_CURRENT_DESKTOP': 'Forge'});
    expect(own, containsAll(['--user-data-dir=/d/chat', '--no-first-run', '--password-store=gnome-libsecret']));
    expect(own, containsAll(['--profile-directory=dc-chat', '--app=https://chat.example.com/app/']));
    final shared = browserArguments(url, id: 'chat', dataDir: null, env: {'XDG_CURRENT_DESKTOP': 'Forge'});
    expect(shared, ['--profile-directory=Default', '--app=https://chat.example.com/app/']);
  });

  test('the browser is the first of the list on PATH', () {
    for (final name in ['vivaldi-stable', 'chromium', 'microsoft-edge-stable']) {
      File('${temp.path}/$name').writeAsStringSync('');
      Process.runSync('chmod', ['755', '${temp.path}/$name']);
    }
    expect(findBrowser({'PATH': temp.path})!.name, 'Chromium');
    expect(findBrowser({'PATH': '/nonexistent'}), isNull);
    expect(findBrowser({}), isNull);
  });

  test('hostile names cannot add lines or keys to a launcher entry', () {
    const names = [
      'A\nExec=rm -rf ~', 'B\r\nIcon=x', '100% %f %u', 'q"uo\'te', r'back\slash $(id) `id`', '[Desktop Action x]', //
      ' lead', 'Z\u0000\u001bz',
    ];
    for (final name in names) {
      final text = desktopEntry(id: 'x', name: name, host: 'e.com', wmClass: 'w\nExec=bad');
      final lines = text.trim().split('\n');
      expect(lines, hasLength(11), reason: name);
      expect(lines.where((l) => l.startsWith('Exec=')), ['Exec=diecast open x'], reason: name);
    }
    expect(escapeValue(r'a\n'), r'a\\n');
    expect(escapeValue('a\nb'), r'a\nb');
    expect(() => desktopEntry(id: 'x y', name: 'n', host: 'h', wmClass: 'w'), throwsArgumentError);
    for (final bad in ['', '..', 'a/b', '-a', 'a-', 'A', 'a b', 'a' * 41]) {
      expect(validId(bad), isFalse, reason: bad);
    }
  });

  test('add writes the entry and icons; ids do not collide', () {
    final a = store.add(name: 'Chat!\nExec=evil', url: url, shared: false);
    final b = store.add(name: 'chat exec evil', url: url, shared: false);
    expect([a.id, b.id], ['chat-exec-evil', 'chat-exec-evil-2']);
    final entry = File(store.desktopFile(a.id)).readAsStringSync();
    expect(entry, contains('Name=Chat! Exec=evil\n'));
    expect(entry, contains('StartupWMClass=brave-chat.example.com__app_-dc-chat-exec-evil\n'));
    for (final s in [48, 64, 96, 128, 256]) {
      expect(File(store.iconFile(a.id, s)).existsSync(), isTrue);
    }
    expect(store.apps().map((x) => x.id), [a.id, b.id]);
    // Names with nothing usable fall back to the host, then to a number.
    expect(store.add(name: '日本', url: url, shared: false).id, 'example');
    // Data left behind keeps its id to itself.
    Directory(store.profile('notes')).createSync(recursive: true);
    expect(store.add(name: 'Notes', url: url, shared: false).id, 'notes-2');
  });

  test('two shared apps cannot have one window id', () {
    store.add(name: 'One', url: url, shared: true);
    expect(() => store.add(name: 'Two', url: normaliseUrl('https://chat.example.com/app/?u=2'), shared: true), refused);
    store.add(name: 'Three', url: url, shared: false);
    store.add(name: 'Four', url: normaliseUrl('https://chat.example.com/other'), shared: true);
  });

  test('update rewrites the entry and keeps the sign-in choice', () {
    final a = store.add(name: 'Chat', url: url, shared: false);
    store.update(a.id, name: 'Talk', url: normaliseUrl('https://talk.example.com'));
    final entry = File(store.desktopFile(a.id)).readAsStringSync();
    expect(entry, contains('Name=Talk\n'));
    expect(entry, contains('brave-talk.example.com__-dc-chat'));
    expect(store.find(a.id)!.shared, isFalse);
    expect(() => store.update('nope', name: 'x', url: url), refused);
  });

  test('remove deletes what it listed, and links are not followed', () {
    final a = store.add(name: 'Chat', url: url, shared: false);
    final outside = Directory('${temp.path}/precious')..createSync();
    File('${outside.path}/keep').writeAsStringSync('me');
    Directory('${store.profile(a.id)}/dc-chat').createSync(recursive: true);
    Link('${store.profile(a.id)}/dc-chat/out').createSync(outside.path);
    final plan = store.planRemoval(a.id);
    expect(plan.data, store.profile(a.id));
    expect(plan.files, hasLength(6));
    store.remove(plan);
    expect(Directory(store.profile(a.id)).existsSync(), isFalse);
    expect(File(store.desktopFile(a.id)).existsSync(), isFalse);
    expect(store.apps(), isEmpty);
    expect(File('${outside.path}/keep').readAsStringSync(), 'me');
  });

  test('keep data, shared apps, and a running browser', () {
    final a = store.add(name: 'Chat', url: url, shared: false);
    Directory(store.profile(a.id)).createSync(recursive: true);
    expect(store.planRemoval(a.id, keepData: true).data, isNull);
    Link('${store.profile(a.id)}/SingletonLock').createSync('host-$pid');
    expect(() => store.remove(store.planRemoval(a.id)), refused);
    expect(store.apps(), hasLength(1));
    store.remove(store.planRemoval(a.id, keepData: true));
    expect(Directory(store.profile(a.id)).existsSync(), isTrue);
    final s = store.add(name: 'Shared', url: url, shared: true);
    expect(store.planRemoval(s.id).data, isNull);
  });

  test('the path guard', () {
    final a = store.add(name: 'Chat', url: url, shared: false);
    final outside = Directory('${temp.path}/precious')..createSync();
    File('${outside.path}/keep').writeAsStringSync('me');
    // The app's folder is a link to somewhere else.
    Directory(store.profiles).createSync(recursive: true);
    Link(store.profile(a.id)).createSync(outside.path);
    expect(() => store.remove(store.planRemoval(a.id)), refused);
    // The profiles folder itself is one.
    Link(store.profile(a.id)).deleteSync();
    Directory(store.profiles).deleteSync();
    Link(store.profiles).createSync(temp.path);
    Directory('${temp.path}/chat').createSync();
    expect(() => store.guardData(store.profile(a.id)), refused);
    for (final bad in [
      temp.path,
      store.root,
      store.profiles,
      '${store.profiles}/..',
      '${store.profiles}/../..',
      '${store.profiles}/chat/..',
      '/',
      outside.path,
    ]) {
      expect(() => store.guardData(bad), refused, reason: bad);
    }
    expect(File('${outside.path}/keep').existsSync(), isTrue);
  });

  test('a meddled list cannot name paths or odd addresses', () {
    Directory(store.root).createSync(recursive: true);
    File('${store.root}/apps.json').writeAsStringSync('''[
      {"id":"../../x","name":"a","url":"https://e.com","shared":false},
      {"id":"ok","name":"a","url":"file:///etc/passwd","shared":false},
      {"id":"good","name":"a\\nb","url":"https://e.com","shared":false}, 7]''');
    expect(store.apps().map((a) => '${a.id} ${a.name}'), ['good a b']);
    File('${store.root}/apps.json').writeAsStringSync('not json');
    expect(store.apps(), isEmpty);
  });
}
