// The Motion page: what it writes to theme.json, and that its preview moves
// as forge-comp does (the numbers are those of motion.rs's tests).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_themes/motion.dart';
import 'package:forge_themes/motion_effects.dart';
import 'package:forge_ui/forge_ui.dart';

const window = Rect.fromLTWH(200, 100, 600, 400), icon = Rect.fromLTWH(941, 1010, 38, 38);

List<Patch> at(String effect, bool hide, double p, {bool into = false}) =>
    patches(effect, hide: hide, p: p, into: into, bounce: 42, window: window, icon: icon, screenHeight: 1080, seed: 3);

void main() {
  test('the curve and the spring are the compositor\'s', () {
    expect(away(.3, true, 0), closeTo(.027, 2e-5));
    expect(away(.3, true, 42), closeTo(-.041796, 2e-5));
    expect(away(.3, false, 42), closeTo(.1152, 2e-5));
    const want = [0.0, .26009, .62293, .87218, .99194, 1.02856, 1.02759, 1.01650, 1.00693];
    for (final (i, v) in springCurve(42, .4, 8).indexed) {
      expect(v, closeTo(want[i], 2e-5));
    }
  });

  test('every effect is whole at one end, gone at the other, sound between', () {
    for (final (hide, names) in [(false, [...showEffects.keys, calm]), (true, [...hideEffects.keys, calm])]) {
      for (final e in names) {
        expect(at(e, hide, 1), isEmpty, reason: e);
        expect(at(e, hide, 0).first.dst.first, window.topLeft, reason: e);
        for (final p in [.05, .5, .95]) {
          final list = at(e, hide, p);
          expect(list, isNotEmpty, reason: e);
          expect(list.every((q) => q.src.length == q.dst.length && q.dst.every((o) => o.isFinite) && q.alpha.isFinite), isTrue, reason: '$e $p');
        }
      }
    }
    // Pour ends inside the icon.
    for (final q in at('pour', true, .999)) {
      expect(q.dst.every(icon.inflate(6).contains), isTrue);
    }
  });

  test('theme.json: presets, odd values, and the rest of the theme kept', () {
    final plain = ForgeTheme.fromJson({'id': 'mine', 'accent': '#112233', 'custom': 7});
    expect(MotionChoice.of(plain), MotionChoice.stillWater);

    final glass = MotionChoice.glass.on(plain).toJson();
    expect(glass['motion'], {'open': 'drop', 'close': 'shatter', 'minimise': 'pour', 'bounce': 42, 'speed': 100});
    expect((glass['id'], glass['custom'], glass['accent']), ('mine', 7, '#112233'));
    expect(MotionChoice.of(ForgeTheme.fromJson(glass)), MotionChoice.glass);

    // Off keeps the choice for later, and any choice turns it on again.
    final off = ForgeTheme.fromJson(MotionChoice.glass.turnedOff().on(plain).toJson());
    expect((off.extra['animations'], off.extra.containsKey('motion')), (0, true));
    final on = MotionChoice.stillWater.on(off).toJson();
    expect(on.containsKey('animations') || on.containsKey('motion'), isFalse);
    // A speed for all animations isn't ours to drop.
    expect(MotionChoice.glass.on(plain.copyWith(extra: {'animations': 1.5})).extra['animations'], 1.5);

    final odd = MotionChoice.of(plain.copyWith(extra: {
      'motion': {'open': 'pour', 'close': 'random', 'minimise': 3, 'bounce': 900, 'speed': 'fast'},
    }));
    expect((odd.open, odd.close, odd.minimise, odd.bounce, odd.speed), (null, 'random', null, 100.0, 100.0));
  });

  testWidgets('the preview plays every part and comes to rest', (tester) async {
    for (final part in MotionPart.values) {
      final key = GlobalKey<MotionPreviewState>();
      await tester.pumpWidget(MaterialApp(
        home: Center(child: SizedBox(width: 600, child: MotionPreview(key: key, palette: ForgePalette.of(forgeGlass), part: part, choice: MotionChoice.glass))),
      ));
      key.currentState!.play();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
}
