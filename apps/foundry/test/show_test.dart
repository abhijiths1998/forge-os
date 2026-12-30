// Every transition is drawn as itself: half way through, no two kinds look the
// same, and none looks like either of its slides.
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/ui/transition_paint.dart';

const size = Size(320, 180);

/// A slide with no two places alike: four colours and a mark.
Future<ui.Image> slide(List<Color> c) {
  final r = ui.PictureRecorder(), canvas = Canvas(r);
  for (var i = 0; i < 4; i++) {
    canvas.drawRect(Rect.fromLTWH(i % 2 * 160, i ~/ 2 * 90, 160, 90), Paint()..color = c[i]);
  }
  canvas.drawCircle(const Offset(70, 50), 30, Paint()..color = c[3]);
  canvas.drawRect(const Rect.fromLTWH(200, 110, 90, 25), Paint()..color = c[0]);
  return r.endRecording().toImage(320, 180);
}

void main() {
  testWidgets('every kind plays as itself', (tester) async {
    await tester.runAsync(() async {
      final from = await slide(const [Color(0xff1f3864), Color(0xff2e7d32), Color(0xff8e24aa), Color(0xffc0504d)]);
      final to = await slide(const [Color(0xffffc000), Color(0xff00b0f0), Color(0xffeeeeee), Color(0xff404040)]);

      Future<(ui.Image, String)> frame(Transition? t, double at) async {
        final r = ui.PictureRecorder();
        TransitionPainter(from: from, to: to, transition: t, progress: AlwaysStoppedAnimation(at)).paint(Canvas(r), size);
        final image = await r.endRecording().toImage(320, 180);
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        return (image, String.fromCharCodes(bytes));
      }

      final first = (await frame(const Transition('fade'), 0)).$2;
      final last = (await frame(null, 1)).$2;
      final seen = <String, String>{first: 'the slide before', last: 'the slide after'};
      final sheet = ui.PictureRecorder(), canvas = Canvas(sheet);
      var cell = 0;
      for (final kind in transitionKinds) {
        if (kind.effect == 'random') continue;
        // A plain cut is instant: only "through black" has a middle.
        final t = Transition(kind.effect, options: kind.effect == 'cut' ? const {'thruBlk': '1'} : const {});
        expect(playable(t, Random(1)).effect, kind.effect);
        final (image, pixels) = await frame(t, kind.effect == 'cut' ? 0.25 : 0.4);
        expect(seen[pixels], isNull, reason: '${kind.label} looks like ${seen[pixels]}');
        seen[pixels] = kind.label;
        expect((await frame(t, 1)).$2, last, reason: '${kind.label} does not end on the new slide');
        canvas.drawImage(image, Offset(cell % 4 * 328, cell ~/ 4 * 188), Paint());
        cell++;
      }
      final out = Platform.environment['SHEET'];
      if (out != null) {
        final all = await sheet.endRecording().toImage(4 * 328, ((cell + 3) ~/ 4) * 188);
        File(out).writeAsBytesSync((await all.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      }
    });
  });
}
