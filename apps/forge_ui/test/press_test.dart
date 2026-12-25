import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

void main() {
  testWidgets('pressing scales to 0.97 over 120 ms', (tester) async {
    final p = ForgePalette.of(forgeGlass);
    await tester.pumpWidget(MaterialApp(
      theme: p.materialTheme(),
      home: Scaffold(body: Center(child: PillButton(palette: p, label: 'Go', onTap: () {}))),
    ));
    double scale() => tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
    final press = await tester.startGesture(tester.getCenter(find.text('Go')));
    await tester.pump();
    expect(scale(), 0.97);
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).duration, const Duration(milliseconds: 120));
    await press.up();
    await tester.pumpAndSettle();
    expect(scale(), 1);
  });
}
