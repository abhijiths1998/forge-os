import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/widgets/presence.dart';

void main() {
  test('content lingers as long as the compositor takes', () {
    expect(slowdownFor(null, true, 1), 1);
    expect(slowdownFor(0.5, true, 1), 2);
    expect(slowdownFor(null, true, 3), 3);
    expect(slowdownFor(0.5, true, 2), 4);
    // Faster never shortens it; off lets go at once.
    expect(slowdownFor(2, true, 1), 1);
    expect(slowdownFor(0, true, 1), 0);
    expect(slowdownFor(false, true, 1), 0);
    expect(slowdownFor(null, false, 1), 0);
  });
}
