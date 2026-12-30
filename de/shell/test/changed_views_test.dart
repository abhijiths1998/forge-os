import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/changed_views.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding with ChangedViewsOnly {}

void main() {
  final binding = _Binding();

  testWidgets('a view is composited only when something in it was painted', (tester) async {
    final text = ValueNotifier('12%');
    var builds = 0;
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: RepaintBoundary(
        child: ValueListenableBuilder(valueListenable: text, builder: (_, t, _) {
          builds++;
          return Center(child: RepaintBoundary(child: Text(t)));
        }),
      ),
    ));
    bool sent() => binding.lastPainted.contains(binding.renderViews.single.owner);
    expect(sent(), isTrue, reason: 'the first frame');

    await tester.pump(const Duration(seconds: 1));
    binding.scheduleFrame();
    await tester.pump();
    expect(sent(), isFalse, reason: 'nothing happened');

    // Rebuilt, but it says what it said.
    text.value = '12% ';
    text.value = '12%';
    await tester.pump();
    expect(builds, 2);
    expect(sent(), isFalse, reason: 'the same figure');

    text.value = '13%';
    await tester.pump();
    expect(sent(), isTrue, reason: 'deep inside repaint boundaries');
    // Outside a frame every view is there (metrics, hit tests).
    expect(binding.renderViews, hasLength(1));
  });
}
