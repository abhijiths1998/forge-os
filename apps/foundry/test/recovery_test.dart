// Two processes, one home: neither clears the other's unsaved work, whatever
// the process list says about it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/files.dart';

import 'apart.dart';

void main() {
  apart();

  test('another running Foundry\'s copies are left alone, and offered once it is gone', () async {
    final other = await Process.start('dart', ['run', 'tool/hold.dart', stateHome!]);
    addTearDown(() => other.kill(ProcessSignal.sigkill));
    final line = await other.stdout.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((l) => l.contains('\t'));
    final [kept, empty] = line.split('\t');

    // Its process is not called "foundry", and even a wrong owner changes nothing.
    for (final owner in [null, '999999999']) {
      if (owner != null) File('$kept/owner').writeAsStringSync(owner);
      if (owner != null) File('$empty/owner').writeAsStringSync(owner);
      expect(Recovery.left(), isEmpty);
      expect(File('$kept/copy.odt').readAsStringSync(), 'unsaved words');
      expect(Directory(empty).existsSync(), isTrue);
    }
    // A window holding a stale list can neither take it nor throw it away.
    final stale = Recovery(Directory(kept), title: 'Theirs', copyName: 'copy.odt');
    expect(stale.adopt(), isFalse);
    await stale.remove();
    expect(File('$kept/copy.odt').existsSync(), isTrue);

    other.kill(ProcessSignal.sigkill);
    await other.exitCode;
    File('$kept/owner').writeAsStringSync('999999999');
    File('$empty/owner').writeAsStringSync('999999999');
    final left = Recovery.left();
    expect([for (final r in left) r.directory.path], [kept]);
    expect(Directory(empty).existsSync(), isFalse);
    expect(left.single.adopt(), isTrue);
    await left.single.remove();
    expect(Directory(kept).existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
