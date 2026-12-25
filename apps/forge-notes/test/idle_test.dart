import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_notes/main.dart';

void main() {
  testWidgets('an idle window asks for no frames', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The test font is far wider than the real one.
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(const NotesApp());
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    var frames = 0;
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (tester.binding.hasScheduledFrame) frames++;
    }
    expect(frames, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
