// A leaf as a PNG, to fill a chart's column with: LibreOffice and PowerPoint
// stretch it to the column, whose height is the number.
import 'dart:io';
import 'dart:typed_data';

import 'ooxml.dart';

/// [layers] drawn in order on a clear ground, [w] x [h] pixels, each a polygon
/// in pixels with its colour and how solid it is. Edges are smoothed.
Uint8List picture(int w, int h, List<(List<P>, String, double)> layers) {
  const n = 3;
  final big = Float64List(w * n * h * n * 4); // premultiplied
  for (final (poly, hex, alpha) in layers) {
    final c = [for (var i = 0; i < 3; i++) int.parse(hex.substring(1 + i * 2, 3 + i * 2), radix: 16) / 255];
    for (var y = 0; y < h * n; y++) {
      final line = (y + .5) / n;
      final crossings = <double>[
        for (var i = 0; i < poly.length; i++)
          if ((poly[i].y > line) != (poly[(i + 1) % poly.length].y > line))
            poly[i].x + (line - poly[i].y) / (poly[(i + 1) % poly.length].y - poly[i].y) * (poly[(i + 1) % poly.length].x - poly[i].x),
      ]..sort();
      for (var k = 0; k + 1 < crossings.length; k += 2) {
        final from = (crossings[k] * n).round().clamp(0, w * n), to = (crossings[k + 1] * n).round().clamp(0, w * n);
        for (var x = from; x < to; x++) {
          final at = (y * w * n + x) * 4;
          for (var i = 0; i < 3; i++) {
            big[at + i] = c[i] * alpha + big[at + i] * (1 - alpha);
          }
          big[at + 3] = alpha + big[at + 3] * (1 - alpha);
        }
      }
    }
  }
  final rows = BytesBuilder();
  for (var y = 0; y < h; y++) {
    rows.addByte(0);
    for (var x = 0; x < w; x++) {
      final sum = [0.0, 0.0, 0.0, 0.0];
      for (var j = 0; j < n; j++) {
        for (var i = 0; i < n; i++) {
          final at = ((y * n + j) * w * n + x * n + i) * 4;
          for (var k = 0; k < 4; k++) {
            sum[k] += big[at + k];
          }
        }
      }
      for (var k = 0; k < 3; k++) {
        rows.addByte(sum[3] == 0 ? 0 : (sum[k] / sum[3] * 255).round());
      }
      rows.addByte((sum[3] / (n * n) * 255).round());
    }
  }
  final table = List<int>.generate(256, (i) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });
  List<int> word(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];
  List<int> chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    var c = 0xffffffff;
    for (final b in body) {
      c = table[(c ^ b) & 255] ^ (c >> 8);
    }
    return [...word(data.length), ...body, ...word(c ^ 0xffffffff)];
  }

  return Uint8List.fromList([
    137, 80, 78, 71, 13, 10, 26, 10,
    ...chunk('IHDR', [...word(w), ...word(h), 8, 6, 0, 0, 0]),
    ...chunk('IDAT', ZLibEncoder(level: 9).convert(rows.takeBytes())),
    ...chunk('IEND', const []),
  ]);
}
