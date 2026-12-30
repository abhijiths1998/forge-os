import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/widgets/common.dart';

void main() {
  testWidgets("Foundry's icons are full tiles, not set on a second one", (tester) async {
    const side = 48;
    await tester.runAsync(() async {
      for (final name in ['foundry', 'lattice', 'showpiece', 'typecast']) {
        final text = File('../../apps/foundry/data/icons/hicolor/scalable/apps/org.forgeos.$name.svg').readAsStringSync();
        final info = await vg.loadPicture(SvgStringLoader(text), null);
        final recorder = ui.PictureRecorder();
        Canvas(recorder)
          ..scale(side / info.size.width, side / info.size.height)
          ..drawPicture(info.picture);
        final image = await recorder.endRecording().toImage(side, side);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        expect(AppTile.coversItsSquare(data!.buffer.asUint8List(), side), isTrue, reason: name);
        image.dispose();
        info.picture.dispose();
      }
    });
  });
}
