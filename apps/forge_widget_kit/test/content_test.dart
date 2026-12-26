import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import 'fake.dart';

void main() {
  late Directory home;
  setUp(() => home = tempHome());
  tearDown(() => home.deleteSync(recursive: true));

  File at(String name) => File('${home.path}/data/forge/widgets/$name');
  String mode(FileSystemEntity f) => (f.statSync().mode & 511).toRadixString(8);

  test('file names', () {
    expect(contentName('todo', '', 'json'), 'todo.json');
    expect(contentName('note', ' Work / home ', 'txt'), 'note-work-home.txt');
    expect(contentName('todo', '../..', 'json'), 'todo.json');
    expect(contentName('todo', 'Üben', 'json'), 'todo-üben.json');
  });

  test('a to-do list: private, both writers\' tasks, unknown fields kept', () {
    final f = at('todo.json');
    final a = TodoList(f), b = TodoList(f);
    a.add('one');
    expect(mode(f), '600');
    expect(mode(f.parent), '700');
    b.add('two');
    a.add('  ');
    a.add('three');
    expect(a.items.map((i) => i.text), ['one', 'two', 'three']);
    a.setDone(a.items[1].id, true);
    a.move(a.items[2].id, a.items[0].id);
    expect(a.items.map((i) => i.text), ['three', 'one', 'two']);
    a.move(a.items[0].id, null);
    expect(a.items.map((i) => i.text), ['one', 'two', 'three']);
    f.writeAsStringSync(f.readAsStringSync().replaceFirst('{', '{"colour": "x",'));
    a.clearDone();
    expect(a.items.map((i) => i.text), ['one', 'three']);
    expect(f.readAsStringSync(), contains('"colour"'));
    a.dispose();
    b.dispose();
  });

  test('a bad list is set aside', () {
    final f = at('todo.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('oops');
    final list = TodoList(f)..add('new');
    expect(File('${f.path}.bad').readAsStringSync(), 'oops');
    expect(list.items.single.text, 'new');
    list.dispose();
  });

  test('a note is saved, privately, and another writer\'s text survives', () {
    final f = at('note.txt');
    final a = Note(f), b = Note(f);
    a
      ..edit('hello')
      ..flush();
    expect(f.readAsStringSync(), 'hello');
    expect(mode(f), '600');
    b.reload();
    expect(b.text, 'hello');
    a
      ..edit('from a')
      ..flush();
    b
      ..edit('from b')
      ..flush();
    expect(f.readAsStringSync(), 'from b');
    expect(File('${f.path}.other').readAsStringSync(), 'from a');
    a.dispose();
    b.dispose();
  });
}
