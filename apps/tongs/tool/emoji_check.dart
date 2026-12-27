// Draws every emoji of assets/emoji.json (skin tones and the category and
// tone icons too) exactly as Tongs styles them, on this system's fonts, and
// looks at the pixels. The text colour is pure magenta: colour glyphs ignore
// it, so any magenta means a text font (or a missing-glyph box) drew it.
//
//   flutter build linux --release -t tool/emoji_check.dart
//   in a desktop: build/…/bundle/tongs --background
//   (then rebuild without -t)
//
// Prints one line per failure and a summary. With TONGS_CHECK_UNSTYLED=1 the
// emoji style is left out, to see that the check catches outlines.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:tongs/emoji.dart';
import 'package:tongs/emoji_style.dart';
import 'package:tongs/native.dart';

const _size = 25.0, _cellW = 64.0, _cellH = 48.0;
const _columns = 10, _perPage = 150;

/// One page of cells, laid out as the grid draws them: a [Text] under the
/// app's own theme, here in magenta.
class _Page extends StatelessWidget {
  const _Page(this.chars, this.keys, this.boundary);

  final List<String> chars;
  final List<GlobalKey> keys;
  final GlobalKey boundary;

  @override
  Widget build(BuildContext context) {
    final unstyled = Platform.environment['TONGS_CHECK_UNSTYLED'] != null;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ForgePalette.current().materialTheme(),
      home: OverflowBox(
        alignment: Alignment.topLeft,
        maxWidth: _cellW * _columns,
        maxHeight: _cellH * (_perPage / _columns),
        child: RepaintBoundary(
          key: boundary,
          child: Material(
            type: MaterialType.transparency,
            child: Wrap(children: [
              for (var i = 0; i < chars.length; i++)
                SizedBox(
                  width: _cellW,
                  height: _cellH,
                  child: Center(
                    child: OverflowBox(
                      maxWidth: 400,
                      child: Center(
                        child: Text(chars[i],
                            key: keys[i],
                            softWrap: false,
                            style: (unstyled ? const TextStyle(fontSize: _size, height: 1.15) : emojiStyle(_size, height: 1.15))
                                .copyWith(color: const Color(0xFFFF00FF))),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

Future<List<String?>> _faults(List<String> chars) async {
  final keys = [for (final _ in chars) GlobalKey()];
  final boundary = GlobalKey();
  runApp(_Page(chars, keys, boundary));
  await WidgetsBinding.instance.endOfFrame;
  await WidgetsBinding.instance.endOfFrame;
  final image = await (boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
  final width = image.width;
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return [
    for (var n = 0; n < chars.length; n++) _fault(data, width, n, keys[n].currentContext!.size!.width),
  ];
}

String? _fault(ByteData data, int width, int n, double textWidth) {
  final x0 = (n % _columns) * _cellW.toInt(), y0 = (n ~/ _columns) * _cellH.toInt();
  var ink = 0, magenta = 0;
  for (var y = y0; y < y0 + _cellH; y++) {
    for (var x = x0; x < x0 + _cellW; x++) {
      final i = (y * width + x) * 4;
      final r = data.getUint8(i), g = data.getUint8(i + 1), b = data.getUint8(i + 2), a = data.getUint8(i + 3);
      if (a < 64) continue;
      ink++;
      // rawRgba is premultiplied.
      if (g * 5 < a && r * 10 > a * 8 && b * 10 > a * 8) magenta++;
    }
  }
  if (ink == 0) return 'nothing drawn';
  if (magenta * 4 > ink) return 'drawn in the text colour';
  // Sequences the font doesn't know come apart into several pictures.
  if (textWidth > _size * 1.7) return 'comes apart';
  return null;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  await Native.listen((_) {});
  final set = EmojiSet.parse(await rootBundle.loadString('assets/emoji.json'));
  final all = <String>[
    for (final e in set.all) ...[e.chars, ...e.tones],
    ...['😀', '👋', '🐻', '🍔', '🚗', '⚽', '💡', '🔣', '🏁', '✋', '✋🏻', '✋🏼', '✋🏽', '✋🏾', '✋🏿'],
  ];
  final newest = [for (final e in set.all) if (e.version >= 16) e];
  final ok = await Native.supported([for (final e in newest) e.chars]);
  // What the app itself leaves out for this font.
  final hidden = {for (var i = 0; i < newest.length; i++) if (!ok[i]) ...[newest[i].chars, ...newest[i].tones]};
  final shown = [for (final c in all) if (!hidden.contains(c)) c];
  var failed = 0, checked = 0;
  for (var from = 0; from < shown.length; from += _perPage) {
    final page = shown.sublist(from, math.min(from + _perPage, shown.length));
    final faults = await _faults(page);
    for (var i = 0; i < page.length; i++) {
      checked++;
      if (faults[i] == null) continue;
      failed++;
      final chars = page[i];
      if (failed <= 40 || chars == '😀' || chars == '😁' || chars == '😅') {
        stdout.writeln('BAD ${chars.runes.map((r) => r.toRadixString(16)).join(' ')} $chars: ${faults[i]}');
      }
    }
  }
  stdout.writeln('emoji-check done: $checked checked, ${hidden.length} hidden, $failed bad');
  await stdout.flush();
  exit(0);
}
