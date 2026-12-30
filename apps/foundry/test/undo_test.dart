// Undo in a presentation, through a real engine (built by `flutter build`).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/engine/engine.dart';

import 'apart.dart';

void main() {
  apart();
  final binary = File('build/linux/x64/release/bundle/foundry-engine');

  test('undo after a rectangle leaves a presentation\'s engine alive', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final s = await DocSession.open(EngineSpec(binary: binary.absolute.path), kind: DocKind.slides);
    Future<void> wait() => Future<void>.delayed(const Duration(seconds: 1));
    s.run('.uno:BasicShapes.rectangle');
    await wait();
    s.run('.uno:Undo');
    await wait();
    s.run('.uno:Redo');
    await wait();
    // Answered only by a living engine.
    await s.engine.values('.uno:CharFontName').timeout(const Duration(seconds: 10));
    expect(s.crashed, isFalse);
    await s.close();
  }, skip: binary.existsSync() ? false : 'no engine built', timeout: const Timeout(Duration(minutes: 3)));
}
