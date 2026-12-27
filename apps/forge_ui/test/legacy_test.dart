import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/legacy.dart';

void main() {
  late Directory base;
  setUp(() => base = Directory.systemTemp.createTempSync('legacy'));
  tearDown(() => base.deleteSync(recursive: true));

  String pick() => appPath(base.path, 'etch', 'forge-notes').substring(base.path.length + 1);
  void make(String name) => Directory('${base.path}/$name').createSync();

  test('only the old folder: used in place, nothing new made', () {
    make('forge-notes');
    expect(pick(), 'forge-notes');
    expect(Directory('${base.path}/etch').existsSync(), isFalse);
  });
  test('only the new folder', () {
    make('etch');
    expect(pick(), 'etch');
  });
  test('both: the new one', () {
    make('etch');
    make('forge-notes');
    expect(pick(), 'etch');
  });
  test('neither: the new one, not yet made', () {
    expect(pick(), 'etch');
    expect(Directory('${base.path}/etch').existsSync(), isFalse);
  });
  test('the old one is a link', () {
    make('elsewhere');
    Link('${base.path}/forge-notes').createSync('${base.path}/elsewhere');
    expect(pick(), 'forge-notes');
  });
  test('the old one is a link to a drive that is away', () {
    Link('${base.path}/forge-notes').createSync('${base.path}/not-mounted');
    expect(pick(), 'forge-notes');
  });
  test('old app ids read as the new ones', () {
    expect(currentAppId('org.forgeos.files'), 'org.forgeos.ingot');
    expect(currentAppId('org.forgeos.files.desktop'), 'org.forgeos.ingot.desktop');
    expect(currentAppId('org.forgeos.ingot'), 'org.forgeos.ingot');
    expect(currentAppId('firefox'), 'firefox');
  });
  test('the same table as forge-ipc', () {
    final rust = File('../../de/crates/forge-ipc/src/legacy.rs').readAsStringSync();
    final table = rust.substring(rust.indexOf('APP_IDS'), rust.indexOf('];'));
    final pairs = {
      for (final m in RegExp(r'\("([^"]+)", "([^"]+)"\)').allMatches(table)) m[1]!: m[2]!,
    };
    expect(pairs, legacyAppIds);
  });
}
