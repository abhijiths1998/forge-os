import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import 'fake.dart';

/// As the shell wrote it before the Widgets app.
const old = '''
{
  "version": 1,
  "desktop": [
    {
      "id": "w1",
      "kind": "bigclock",
      "x": 580,
      "y": 100,
      "w": 760,
      "h": 200,
      "options": {
        "center": true
      }
    }
  ],
  "board": [
    {
      "id": "b1",
      "kind": "clock",
      "x": 0,
      "y": 0,
      "w": 300,
      "h": 150
    }
  ]
}''';

void main() {
  late Directory home;
  late File file;
  final open = <WidgetsStore>[];

  setUp(() {
    home = tempHome();
    file = File('${home.path}/config/forge/widgets.json')..createSync(recursive: true);
  });
  tearDown(() {
    for (final s in open) {
      s.dispose();
    }
    open.clear();
    home.deleteSync(recursive: true);
  });

  Future<WidgetsStore> store() async {
    final s = WidgetsStore();
    open.add(s);
    await s.load();
    return s;
  }

  Map<String, dynamic> disk() => jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  List<String> ids(String list) => [for (final e in disk()[list] as List) if (e is Map) e['id'] as String];

  test('an existing file loads and stays byte for byte', () async {
    file.writeAsStringSync(old);
    final s = await store();
    expect(s.needsSeed, false);
    expect(s.desktop.single.kind, 'bigclock');
    expect(s.board.single.h, 150);
    s.seed(const Size(1920, 1030));
    expect(file.readAsStringSync(), old);
    s.flush();
    expect(jsonDecode(file.readAsStringSync()), jsonDecode(old));
  });

  test('the first desktop is the big clock only', () async {
    file.deleteSync();
    final s = await store();
    expect(s.needsSeed, true);
    s.seed(const Size(1920, 1030));
    s.flush();
    expect([for (final e in disk()['desktop'] as List) e['kind']], ['bigclock']);
  });

  test('two writers keep each other\'s changes', () async {
    file.writeAsStringSync(old);
    final shell = await store(), app = await store();
    app.desktop.add(WidgetSpec(id: 'n1', kind: 'todo', x: 10, y: 20));
    app.desktop.first.options['format'] = '12';
    app.flush();
    // The shell hasn't looked since: it drags the clock and saves.
    shell.desktop.first
      ..x = 40
      ..options['center'] = false;
    shell.flush();
    expect(ids('desktop'), ['w1', 'n1']);
    final clock = (disk()['desktop'] as List).first as Map;
    expect(clock['x'], 40);
    expect(clock['options'], {'center': false, 'format': '12'});
    expect(shell.desktop.map((w) => w.id), ['w1', 'n1']);
  });

  test('a removal by one writer isn\'t undone by the other', () async {
    file.writeAsStringSync(old);
    final shell = await store(), app = await store();
    app.remove(app.desktop.first);
    app.flush();
    shell.desktop.first.x = 1;
    shell.board.add(WidgetSpec(id: 'b2', kind: 'storage'));
    shell.flush();
    expect(ids('desktop'), isEmpty);
    expect(ids('board'), ['b1', 'b2']);
  });

  test('a reload keeps the object and what isn\'t saved yet', () async {
    file.writeAsStringSync(old);
    final shell = await store(), app = await store();
    final held = shell.desktop.first..y = 64;
    app.desktop.first.w = 800;
    app.flush();
    shell.reload();
    expect(identical(shell.desktop.first, held), true);
    expect((held.w, held.y), (800, 64));
    shell.flush();
    expect((disk()['desktop'] as List).first, containsPair('y', 64));
    expect((disk()['desktop'] as List).first, containsPair('w', 800));
  });

  test('the board\'s new order is written', () async {
    file.writeAsStringSync(old);
    final s = await store();
    s.board.add(WidgetSpec(id: 'b2', kind: 'storage'));
    s.flush();
    s.board.insert(0, s.board.removeAt(1));
    s.flush();
    expect(ids('board'), ['b2', 'b1']);
  });

  test('unknown fields and kinds are kept', () async {
    file.writeAsStringSync(jsonEncode({
      'version': 2,
      'layout': {'name': 'mine'},
      'desktop': [
        {'id': 'z', 'kind': 'hologram', 'x': 4.5, 'pinned': true, 'options': {'depth': 3}},
        'a note to self',
        {'kind': 'clock'},
      ],
    }));
    final s = await store();
    s.board.add(WidgetSpec(id: 'b', kind: 'clock'));
    s.desktop.first.y = 8;
    s.flush();
    final d = disk();
    expect(d['version'], 2);
    expect(d['layout'], {'name': 'mine'});
    final z = (d['desktop'] as List).first as Map;
    expect(z, containsPair('kind', 'hologram'));
    expect(z, containsPair('pinned', true));
    expect(z, containsPair('x', 4.5));
    expect(z, containsPair('y', 8));
    expect(z['options'], {'depth': 3});
    expect(d['desktop'], contains('a note to self'));
    expect((d['desktop'] as List).length, 3);
  });

  test('a file that can\'t be read is moved aside, not written over', () async {
    file.writeAsStringSync('{"desktop": [');
    final s = await store();
    expect(File('${file.path}.bad').readAsStringSync(), '{"desktop": [');
    expect(s.needsSeed, true);
    s.seed(const Size(1920, 1030));
    s.flush();
    expect(ids('desktop').length, 1);
    // Broken again while running: kept too.
    file.writeAsStringSync('not json');
    s.reload();
    expect(s.desktop.length, 1);
    s.desktop.first.x = 3;
    s.flush();
    expect(File('${file.path}.bad.1').readAsStringSync(), 'not json');
    expect(ids('desktop').length, 1);
  });
}
