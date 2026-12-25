import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';

void main() {
  test('text on any accent keeps 4.5:1', () {
    for (var h = 0; h < 360; h += 10) {
      for (var l = 0; l <= 20; l++) {
        for (final s in [0.0, 0.5, 1.0]) {
          final a = HSLColor.fromAHSL(1, h.toDouble(), s, l / 20).toColor();
          final x = a.computeLuminance(), y = textOn(a).computeLuminance();
          final ratio = (x > y ? x + 0.05 : y + 0.05) / (x > y ? y + 0.05 : x + 0.05);
          expect(ratio, greaterThanOrEqualTo(4.5), reason: '$a');
        }
      }
    }
  });

  test('the dusk accent takes the design\'s ink, the day one white', () {
    expect(textOn(const Color(0xFFF4B08F)), const Color(0xFF2A1A22));
    expect(textOn(const Color(0xFF1F6D6B)), const Color(0xFFFFFFFF));
  });
}
